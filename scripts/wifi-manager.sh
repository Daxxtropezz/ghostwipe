#!/usr/bin/env bash

# wifi-manager.sh
#
# Supported:
#   - Windows Git Bash / Bash -> netsh
#   - macOS Bash / Zsh        -> networksetup + security
#   - Linux Bash / Zsh        -> nmcli
#
# Features:
#   1. List saved Wi-Fi profiles
#   2. Select a profile
#   3. Show profile details
#   4. Show saved password (when available/authorized)
#   5. Forget/delete saved profile
#   6. Rescan saved profiles
#
# Run:
#   bash wifi-manager.sh
#   zsh wifi-manager.sh

set -u

# ------------------------------------------------------------
# Colors
# ------------------------------------------------------------

if [ -t 1 ]; then
    RESET='\033[0m'
    BOLD='\033[1m'
    RED='\033[31m'
    GREEN='\033[32m'
    YELLOW='\033[33m'
    CYAN='\033[36m'
else
    RESET=''
    BOLD=''
    RED=''
    GREEN=''
    YELLOW=''
    CYAN=''
fi

OS=""
PROFILES=()

pause() {
    printf "\nPress Enter to continue..."
    read -r _
}

header() {
    clear 2>/dev/null || true

    printf "${CYAN}${BOLD}"
    printf '%s\n' "=============================================="
    printf '%s\n' "             Wi-Fi Profile Manager"
    printf '%s\n' "=============================================="
    printf "${RESET}\n"

    printf "Platform: ${GREEN}%s${RESET}\n\n" "$OS"
}

detect_os() {
    case "$(uname -s 2>/dev/null || printf unknown)" in
        Darwin*)
            OS="macOS"
            ;;
        Linux*)
            if command -v cmd.exe >/dev/null 2>&1 &&
               command -v netsh.exe >/dev/null 2>&1; then
                OS="Windows"
            else
                OS="Linux"
            fi
            ;;
        MINGW*|MSYS*|CYGWIN*)
            OS="Windows"
            ;;
        *)
            if command -v netsh.exe >/dev/null 2>&1; then
                OS="Windows"
            else
                OS="Unknown"
            fi
            ;;
    esac
}

check_requirements() {
    case "$OS" in
        Windows)
            command -v netsh.exe >/dev/null 2>&1 || {
                echo "ERROR: netsh.exe was not found."
                exit 1
            }
            ;;

        macOS)
            command -v networksetup >/dev/null 2>&1 || {
                echo "ERROR: networksetup was not found."
                exit 1
            }

            command -v security >/dev/null 2>&1 || {
                echo "ERROR: macOS security command was not found."
                exit 1
            }
            ;;

        Linux)
            command -v nmcli >/dev/null 2>&1 || {
                echo "ERROR: nmcli was not found."
                echo "This script currently expects NetworkManager."
                exit 1
            }
            ;;

        *)
            echo "Unsupported operating system."
            exit 1
            ;;
    esac
}

# ------------------------------------------------------------
# Windows
# ------------------------------------------------------------

windows_load_profiles() {
    PROFILES=()

    while IFS= read -r line; do
        case "$line" in
            *":"*)
                name="${line#*:}"

                # trim leading/trailing spaces + CR
                name="$(printf '%s' "$name" |
                    sed 's/\r$//' |
                    sed 's/^[[:space:]]*//' |
                    sed 's/[[:space:]]*$//')"

                [ -n "$name" ] && PROFILES+=("$name")
                ;;
        esac
    done < <(
        netsh.exe wlan show profiles 2>/dev/null |
        sed -n '/All User Profile[[:space:]]*:/p'
    )
}

windows_details() {
    profile="$1"

    netsh.exe wlan show profile \
        name="$profile" \
        key=clear
}

windows_password() {
    profile="$1"

    output="$(
        netsh.exe wlan show profile \
            name="$profile" \
            key=clear 2>/dev/null
    )"

    password="$(
        printf '%s\n' "$output" |
        sed -n 's/^[[:space:]]*Key Content[[:space:]]*:[[:space:]]*//p' |
        sed 's/\r$//'
    )"

    if [ -n "$password" ]; then
        printf '%s\n' "$password"
    else
        printf '%s\n' \
            "Password unavailable, profile is open, or permission is insufficient."
    fi
}

windows_delete() {
    profile="$1"

    netsh.exe wlan delete profile name="$profile"
}

# ------------------------------------------------------------
# macOS
# ------------------------------------------------------------

mac_wifi_device() {
    networksetup -listallhardwareports |
    awk '
        /Hardware Port: (Wi-Fi|AirPort)/ {
            getline
            sub(/^Device: /, "")
            print
            exit
        }
    '
}

mac_load_profiles() {
    PROFILES=()

    device="$(mac_wifi_device)"

    if [ -z "$device" ]; then
        return
    fi

    while IFS= read -r line; do
        # Skip first heading line
        case "$line" in
            "Preferred networks on "*)
                continue
                ;;
        esac

        name="$(printf '%s' "$line" |
            sed 's/^[[:space:]]*//' |
            sed 's/[[:space:]]*$//')"

        [ -n "$name" ] && PROFILES+=("$name")

    done < <(
        networksetup -listpreferredwirelessnetworks "$device" 2>/dev/null
    )
}

mac_details() {
    profile="$1"
    device="$(mac_wifi_device)"

    printf "SSID: %s\n" "$profile"
    printf "Wi-Fi device: %s\n" "$device"

    printf "\nSaved credential:\n"
    printf "Use option 2 to request the password from Keychain.\n"

    printf "\nCurrent Wi-Fi information:\n"

    if command -v ipconfig >/dev/null 2>&1; then
        ipconfig getsummary "$device" 2>/dev/null || true
    fi
}

mac_password() {
    profile="$1"

    # macOS may display a Keychain authorization dialog.
    password="$(
        security find-generic-password \
            -D "AirPort network password" \
            -a "$profile" \
            -gw 2>/dev/null
    )"

    if [ -n "$password" ]; then
        printf '%s\n' "$password"
        return
    fi

    # Some macOS versions/keychains resolve by service instead.
    password="$(
        security find-generic-password \
            -s "$profile" \
            -gw 2>/dev/null
    )"

    if [ -n "$password" ]; then
        printf '%s\n' "$password"
    else
        printf '%s\n' \
            "Password not found or Keychain access was not authorized."
    fi
}

mac_delete() {
    profile="$1"
    device="$(mac_wifi_device)"

    networksetup \
        -removepreferredwirelessnetwork \
        "$device" \
        "$profile"
}

# ------------------------------------------------------------
# Linux / NetworkManager
# ------------------------------------------------------------

linux_load_profiles() {
    PROFILES=()

    while IFS= read -r line; do
        [ -n "$line" ] && PROFILES+=("$line")
    done < <(
        nmcli -t \
            -f NAME,TYPE \
            connection show 2>/dev/null |
        awk -F: '$2 == "802-11-wireless" {
            sub(/:802-11-wireless$/, "")
            print
        }'
    )
}

linux_details() {
    profile="$1"

    nmcli connection show "$profile"
}

linux_password() {
    profile="$1"

    password="$(
        nmcli --show-secrets \
            -g 802-11-wireless-security.psk \
            connection show "$profile" 2>/dev/null
    )"

    if [ -n "$password" ]; then
        printf '%s\n' "$password"
    else
        printf '%s\n' \
            "No stored PSK found or permission is insufficient."
    fi
}

linux_delete() {
    profile="$1"

    nmcli connection delete "$profile"
}

# ------------------------------------------------------------
# Portable wrappers
# ------------------------------------------------------------

load_profiles() {
    case "$OS" in
        Windows)
            windows_load_profiles
            ;;
        macOS)
            mac_load_profiles
            ;;
        Linux)
            linux_load_profiles
            ;;
    esac
}

show_details() {
    case "$OS" in
        Windows)
            windows_details "$1"
            ;;
        macOS)
            mac_details "$1"
            ;;
        Linux)
            linux_details "$1"
            ;;
    esac
}

show_password() {
    case "$OS" in
        Windows)
            windows_password "$1"
            ;;
        macOS)
            mac_password "$1"
            ;;
        Linux)
            linux_password "$1"
            ;;
    esac
}

delete_profile() {
    case "$OS" in
        Windows)
            windows_delete "$1"
            ;;
        macOS)
            mac_delete "$1"
            ;;
        Linux)
            linux_delete "$1"
            ;;
    esac
}

# ------------------------------------------------------------
# Profile selection
# ------------------------------------------------------------

select_profile() {
    while true; do
        header
        load_profiles

        if [ "${#PROFILES[@]}" -eq 0 ]; then
            echo "No saved Wi-Fi profiles found."
            pause
            return 1
        fi

        printf "${BOLD}Saved Wi-Fi Profiles${RESET}\n\n"

        i=1
        for profile in "${PROFILES[@]}"; do
            printf "  ${CYAN}%2d)${RESET} %s\n" "$i" "$profile"
            i=$((i + 1))
        done

        printf "\n   ${YELLOW}0)${RESET} Back\n\n"
        printf "Select Wi-Fi: "

        read -r choice

        case "$choice" in
            0)
                return 1
                ;;
            ''|*[!0-9]*)
                echo "Invalid selection."
                sleep 1
                continue
                ;;
        esac

        if [ "$choice" -ge 1 ] &&
           [ "$choice" -le "${#PROFILES[@]}" ]; then

            SELECTED_PROFILE="${PROFILES[$((choice - 1))]}"
            return 0
        fi

        echo "Invalid selection."
        sleep 1
    done
}

# ------------------------------------------------------------
# Selected Wi-Fi menu
# ------------------------------------------------------------

profile_menu() {
    profile="$1"

    while true; do
        header

        printf "Selected Wi-Fi: ${GREEN}${BOLD}%s${RESET}\n\n" "$profile"

        printf "  1) Show profile details\n"
        printf "  2) Show saved password\n"
        printf "  3) Forget/delete this Wi-Fi\n"
        printf "  4) Select another Wi-Fi\n"
        printf "  0) Main menu\n\n"

        printf "Choose: "
        read -r option

        case "$option" in
            1)
                header
                printf "${BOLD}Details: %s${RESET}\n\n" "$profile"

                show_details "$profile"

                pause
                ;;

            2)
                header

                printf "${BOLD}Saved password: %s${RESET}\n\n" "$profile"

                printf "${YELLOW}"
                printf "This may require administrator or Keychain authorization."
                printf "${RESET}\n\n"

                password="$(show_password "$profile")"

                printf "Password: ${GREEN}%s${RESET}\n" "$password"

                pause
                ;;

            3)
                header

                printf "${RED}${BOLD}Forget Wi-Fi${RESET}\n\n"
                printf "Profile: %s\n\n" "$profile"

                printf "This removes the saved Wi-Fi configuration from this computer.\n"
                printf "It will no longer appear in future saved-profile scans.\n\n"

                printf "Type DELETE to confirm: "
                read -r confirm

                if [ "$confirm" = "DELETE" ]; then
                    printf "\n"

                    if delete_profile "$profile"; then
                        printf "\n${GREEN}Profile deleted.${RESET}\n"
                    else
                        printf "\n${RED}Could not delete profile.${RESET}\n"
                    fi

                    pause
                    return
                else
                    printf "\nCancelled.\n"
                    sleep 1
                fi
                ;;

            4)
                return
                ;;

            0)
                return 2
                ;;

            *)
                echo "Invalid option."
                sleep 1
                ;;
        esac
    done
}

# ------------------------------------------------------------
# Main menu
# ------------------------------------------------------------

main() {
    detect_os
    check_requirements

    while true; do
        header

        printf "  1) Scan/list saved Wi-Fi profiles\n"
        printf "  2) Rescan\n"
        printf "  0) Exit\n\n"

        printf "Choose: "
        read -r option

        case "$option" in
            1|2)
                while select_profile; do
                    profile_menu "$SELECTED_PROFILE"
                    status=$?

                    if [ "$status" -eq 2 ]; then
                        break
                    fi
                done
                ;;

            0)
                printf "\nGoodbye.\n"
                exit 0
                ;;

            *)
                echo "Invalid option."
                sleep 1
                ;;
        esac
    done
}

main "$@"