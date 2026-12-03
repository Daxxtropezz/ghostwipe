#!/usr/bin/env bash

# ============================================================
# Cross-Platform System Repair & Maintenance Tool
# Supports:
#   - Windows Git Bash / MSYS / MINGW
#   - macOS Bash / Zsh
#   - Linux Bash / Zsh
#
# Run:
#   bash system_repair.sh
#   zsh system_repair.sh
# ============================================================

# ------------------------------------------------------------
# Detect operating system
# ------------------------------------------------------------

detect_os() {
    case "$(uname -s 2>/dev/null)" in
        MINGW*|MSYS*|CYGWIN*)
            OS="windows"
            ;;
        Darwin*)
            OS="macos"
            ;;
        Linux*)
            OS="linux"
            ;;
        *)
            OS="unknown"
            ;;
    esac
}

# ------------------------------------------------------------
# UI helpers
# ------------------------------------------------------------

line() {
    printf '%s\n' "============================================================"
}

pause_screen() {
    printf '\nPress Enter to continue...'
    read -r _
}

header() {
    clear 2>/dev/null || true

    line
    echo " SYSTEM REPAIR & MAINTENANCE TOOL"
    line
    echo " Detected OS : $OS"
    line
}

# ------------------------------------------------------------
# Windows commands
# ------------------------------------------------------------

windows_network() {
    echo "Releasing IP..."
    ipconfig.exe /release

    echo
    echo "Flushing DNS..."
    ipconfig.exe /flushdns

    echo
    echo "Renewing IP..."
    ipconfig.exe /renew
}

windows_cleanup() {
    echo "Cleaning Windows temporary files..."

    powershell.exe -NoProfile -Command \
        'Remove-Item "$env:TEMP\*" -Recurse -Force -ErrorAction SilentlyContinue'

    powershell.exe -NoProfile -Command \
        'Remove-Item "$env:WINDIR\Temp\*" -Recurse -Force -ErrorAction SilentlyContinue'

    echo
    echo "Cleaning Prefetch..."

    powershell.exe -NoProfile -Command \
        'Remove-Item "$env:WINDIR\Prefetch\*" -Recurse -Force -ErrorAction SilentlyContinue'

    echo
    echo "Cleanup finished."
}

windows_repair() {
    echo "Running System File Checker..."
    sfc.exe /scannow

    echo
    echo "Running DISM image repair..."
    DISM.exe /Online /Cleanup-Image /RestoreHealth
}

# ------------------------------------------------------------
# Linux commands
# ------------------------------------------------------------

linux_network() {
    echo "Flushing DNS cache..."

    if command -v resolvectl >/dev/null 2>&1; then
        sudo resolvectl flush-caches
    elif command -v systemd-resolve >/dev/null 2>&1; then
        sudo systemd-resolve --flush-caches
    else
        echo "No systemd DNS cache command detected."
    fi

    echo
    echo "Renewing network connection..."

    if command -v nmcli >/dev/null 2>&1; then
        CONNECTION="$(nmcli -t -f NAME connection show --active 2>/dev/null | head -n 1)"

        if [ -n "$CONNECTION" ]; then
            sudo nmcli connection down "$CONNECTION"
            sudo nmcli connection up "$CONNECTION"
        else
            echo "No active NetworkManager connection found."
        fi

    elif command -v dhclient >/dev/null 2>&1; then
        sudo dhclient -r
        sudo dhclient

    else
        echo "No supported DHCP/network manager detected."
    fi
}

linux_cleanup() {
    echo "Cleaning temporary files..."

    sudo find /tmp \
        -mindepth 1 \
        -maxdepth 1 \
        -user "$(id -u)" \
        -exec rm -rf -- {} + 2>/dev/null || true

    if command -v journalctl >/dev/null 2>&1; then
        echo
        echo "Cleaning old journal logs..."
        sudo journalctl --vacuum-time=7d
    fi

    echo
    echo "Cleaning package cache..."

    if command -v apt-get >/dev/null 2>&1; then
        sudo apt-get clean
    elif command -v dnf >/dev/null 2>&1; then
        sudo dnf clean all
    elif command -v yum >/dev/null 2>&1; then
        sudo yum clean all
    elif command -v pacman >/dev/null 2>&1; then
        sudo pacman -Sc
    fi

    echo
    echo "Cleanup finished."
}

linux_repair() {
    echo "Linux does not have direct SFC/DISM equivalents."
    echo "Running available package integrity/repair operations..."
    echo

    if command -v apt-get >/dev/null 2>&1; then

        sudo dpkg --configure -a
        sudo apt-get -f install

    elif command -v dnf >/dev/null 2>&1; then

        sudo dnf check

    elif command -v yum >/dev/null 2>&1; then

        sudo yum check

    elif command -v pacman >/dev/null 2>&1; then

        sudo pacman -Qk

    else
        echo "No supported package manager detected."
    fi

    echo
    echo "Filesystem-level checks usually require offline/recovery"
    echo "mode and are intentionally not started automatically."
}

# ------------------------------------------------------------
# macOS commands
# ------------------------------------------------------------

mac_network() {
    echo "Flushing DNS cache..."

    sudo dscacheutil -flushcache
    sudo killall -HUP mDNSResponder 2>/dev/null || true

    echo
    echo "Renewing DHCP lease..."

    SERVICE="$(networksetup -listallnetworkservices 2>/dev/null |
        sed '1d' |
        grep -v '^\*' |
        head -n 1)"

    if [ -n "$SERVICE" ]; then
        sudo ipconfig set "$(networksetup -listallhardwareports |
            awk -v service="$SERVICE" '
            $0 ~ service {getline; getline; print $2; exit}
            ')" DHCP 2>/dev/null || true
    fi

    echo "Network refresh finished."
}

mac_cleanup() {
    echo "Cleaning user temporary/cache files..."

    rm -rf "${TMPDIR:?}"* 2>/dev/null || true

    echo
    echo "Cleaning user caches..."

    rm -rf "$HOME/Library/Caches/"* 2>/dev/null || true

    echo
    echo "Cleanup finished."
}

mac_repair() {
    echo "macOS does not provide direct SFC/DISM equivalents."
    echo
    echo "Verifying startup volume..."

    diskutil verifyVolume / || true

    echo
    echo "For filesystem repair, macOS may require Recovery Mode"
    echo "and Disk Utility First Aid."
}

# ------------------------------------------------------------
# Command printer
# ------------------------------------------------------------

print_commands() {
    header

    echo "Which operating system?"
    echo
    echo "1) Windows"
    echo "2) Linux"
    echo "3) macOS"
    echo
    printf "Select: "
    read -r print_os

    echo
    echo "Which command group?"
    echo
    echo "1) Network Reset / DNS / IP"
    echo "2) Temporary File Cleanup"
    echo "3) System Repair"
    echo
    printf "Select: "
    read -r group

    echo
    line
    echo "COPY ONLY THE COMMANDS BELOW"
    line

    case "$print_os:$group" in

        # Windows Network
        1:1)
            cat <<'EOF'
ipconfig /release
ipconfig /flushdns
ipconfig /renew
EOF
            ;;

        # Windows Cleanup
        1:2)
            cat <<'EOF'
del /q /f /s "%TEMP%\*" 2>nul
del /q /f /s "%WINDIR%\Temp\*" 2>nul
del /q /f /s "%WINDIR%\Prefetch\*" 2>nul
EOF
            ;;

        # Windows Repair
        1:3)
            cat <<'EOF'
sfc /scannow
DISM /Online /Cleanup-Image /RestoreHealth
EOF
            ;;

        # Linux Network
        2:1)
            cat <<'EOF'
sudo resolvectl flush-caches
sudo dhclient -r
sudo dhclient
EOF
            ;;

        # Linux Cleanup
        2:2)
            cat <<'EOF'
sudo find /tmp -mindepth 1 -maxdepth 1 -user "$(id -u)" -exec rm -rf -- {} +
sudo journalctl --vacuum-time=7d
sudo apt-get clean
EOF
            ;;

        # Linux Repair
        2:3)
            cat <<'EOF'
sudo dpkg --configure -a
sudo apt-get -f install
sudo apt-get update
EOF
            ;;

        # macOS Network
        3:1)
            cat <<'EOF'
sudo dscacheutil -flushcache
sudo killall -HUP mDNSResponder
EOF
            ;;

        # macOS Cleanup
        3:2)
            cat <<'EOF'
rm -rf "${TMPDIR:?}"*
rm -rf "$HOME/Library/Caches/"*
EOF
            ;;

        # macOS Repair
        3:3)
            cat <<'EOF'
diskutil verifyVolume /
EOF
            ;;

        *)
            echo "Invalid selection."
            ;;
    esac

    line
    pause_screen
}

# ------------------------------------------------------------
# Execute selected maintenance group
# ------------------------------------------------------------

execute_group() {
    group="$1"

    header

    case "$OS:$group" in

        windows:1)
            windows_network
            ;;

        windows:2)
            windows_cleanup
            ;;

        windows:3)
            windows_repair
            ;;

        linux:1)
            linux_network
            ;;

        linux:2)
            linux_cleanup
            ;;

        linux:3)
            linux_repair
            ;;

        macos:1)
            mac_network
            ;;

        macos:2)
            mac_cleanup
            ;;

        macos:3)
            mac_repair
            ;;

        *)
            echo "Unsupported operating system."
            ;;
    esac

    pause_screen
}

# ------------------------------------------------------------
# Main menu
# ------------------------------------------------------------

detect_os

while true; do

    header

    echo "Select an option:"
    echo
    echo "1) Network Reset"
    echo "   Release/Renew IP + Flush DNS"
    echo
    echo "2) Temporary File Cleanup"
    echo "   Temp files + caches"
    echo
    echo "3) System Repair"
    echo "   OS integrity/repair tools"
    echo
    echo "4) Print Commands for Another Machine"
    echo
    echo "0) Exit"
    echo
    line

    printf "Select: "
    read -r choice

    case "$choice" in
        1)
            execute_group 1
            ;;
        2)
            execute_group 2
            ;;
        3)
            execute_group 3
            ;;
        4)
            print_commands
            ;;
        0)
            echo "Exiting."
            exit 0
            ;;
        *)
            echo "Invalid selection."
            sleep 1
            ;;
    esac

done