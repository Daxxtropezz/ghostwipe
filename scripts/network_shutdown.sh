#!/usr/bin/env bash
#
# network_shutdown.sh
#
# Local LAN/Wi-Fi device scanner + multi-select remote shutdown.
#
# Supported controller environments:
#   - Windows Git Bash / MSYS2 / MINGW
#   - Linux Bash
#   - macOS Bash
#   - Zsh when run as: bash network_shutdown.sh
#
# Shutdown methods:
#   Linux/macOS -> SSH
#   Windows     -> PowerShell Remoting / WinRM
#
# Use only on devices you own or administer.
#

set -u

# ============================================================
# Configuration
# ============================================================

SCAN_TIMEOUT=1
PARALLEL_JOBS=32

# Temporary files
TMP_BASE="${TMPDIR:-/tmp}/network_shutdown_$$"
SCAN_FILE="${TMP_BASE}_scan"
PING_FILE="${TMP_BASE}_ping"

trap 'rm -f "${TMP_BASE}"* 2>/dev/null || true' EXIT INT TERM

# ============================================================
# Platform detection
# ============================================================

UNAME="$(uname -s 2>/dev/null || echo unknown)"

case "$UNAME" in
    MINGW*|MSYS*|CYGWIN*)
        PLATFORM="windows"
        ;;
    Darwin*)
        PLATFORM="macos"
        ;;
    Linux*)
        PLATFORM="linux"
        ;;
    *)
        PLATFORM="unknown"
        ;;
esac

# ============================================================
# Colors
# ============================================================

if [ -t 1 ]; then
    RESET='\033[0m'
    BOLD='\033[1m'
    GREEN='\033[32m'
    YELLOW='\033[33m'
    RED='\033[31m'
    CYAN='\033[36m'
    DIM='\033[2m'
else
    RESET=''
    BOLD=''
    GREEN=''
    YELLOW=''
    RED=''
    CYAN=''
    DIM=''
fi

CHECK="${GREEN}✓${RESET}"

# ============================================================
# Utility
# ============================================================

command_exists() {
    command -v "$1" >/dev/null 2>&1
}

pause() {
    printf "\nPress Enter to continue..."
    read -r _
}

clear_screen() {
    if command_exists clear; then
        clear
    else
        printf '\033[2J\033[H'
    fi
}

is_valid_ipv4() {
    case "$1" in
        *.*.*.*) return 0 ;;
        *)       return 1 ;;
    esac
}

# ============================================================
# Get local IPv4
# ============================================================

get_local_ip() {

    LOCAL_IP=""

    case "$PLATFORM" in

        windows)
            # PowerShell gives much more reliable results than parsing ipconfig.
            if command_exists powershell.exe; then

                LOCAL_IP="$(
                    powershell.exe -NoProfile -Command \
                    "Get-NetIPAddress -AddressFamily IPv4 |
                     Where-Object {
                         \$_.IPAddress -notlike '127.*' -and
                         \$_.IPAddress -notlike '169.254.*' -and
                         \$_.InterfaceAlias -notmatch 'Loopback'
                     } |
                     Sort-Object InterfaceMetric |
                     Select-Object -First 1 -ExpandProperty IPAddress" \
                    2>/dev/null |
                    tr -d '\r' |
                    head -n 1
                )"
            fi
            ;;

        linux)
            if command_exists ip; then
                LOCAL_IP="$(
                    ip route get 1.1.1.1 2>/dev/null |
                    awk '
                    {
                        for (i=1; i<=NF; i++) {
                            if ($i=="src") {
                                print $(i+1)
                                exit
                            }
                        }
                    }'
                )"
            fi
            ;;

        macos)
            if command_exists route; then
                IFACE="$(
                    route -n get default 2>/dev/null |
                    awk '/interface:/ {print $2; exit}'
                )"

                if [ -n "${IFACE:-}" ]; then
                    LOCAL_IP="$(ipconfig getifaddr "$IFACE" 2>/dev/null || true)"
                fi
            fi
            ;;
    esac

    # Generic fallback
    if [ -z "$LOCAL_IP" ] && command_exists hostname; then
        LOCAL_IP="$(
            hostname -I 2>/dev/null |
            awk '{print $1}'
        )"
    fi

    if ! is_valid_ipv4 "$LOCAL_IP"; then
        return 1
    fi

    return 0
}

# ============================================================
# Calculate /24 subnet
# ============================================================

get_subnet() {

    IFS='.' read -r A B C D <<EOF
$LOCAL_IP
EOF

    NETWORK_PREFIX="${A}.${B}.${C}"
    NETWORK="${NETWORK_PREFIX}.0/24"
}

# ============================================================
# Ping
# ============================================================

ping_host() {

    IP="$1"

    case "$PLATFORM" in

        windows)
            ping -n 1 -w 500 "$IP" >/dev/null 2>&1
            ;;

        macos)
            ping -c 1 -W 500 "$IP" >/dev/null 2>&1
            ;;

        *)
            ping -c 1 -W "$SCAN_TIMEOUT" "$IP" >/dev/null 2>&1
            ;;
    esac
}

# ============================================================
# Populate ARP / neighbor table
# ============================================================

populate_neighbors() {

    : > "$PING_FILE"

    printf "${CYAN}Scanning 254 addresses"

    ACTIVE=0

    i=1
    while [ "$i" -le 254 ]; do

        IP="${NETWORK_PREFIX}.${i}"

        (
            if ping_host "$IP"; then
                printf '%s\n' "$IP" >> "$PING_FILE"
            fi
        ) &

        ACTIVE=$((ACTIVE + 1))

        if [ "$ACTIVE" -ge "$PARALLEL_JOBS" ]; then
            wait
            ACTIVE=0
            printf "."
        fi

        i=$((i + 1))
    done

    wait

    printf "${RESET}\n"
}

# ============================================================
# Nmap discovery
# ============================================================

scan_nmap() {

    printf "${CYAN}Using nmap discovery...${RESET}\n\n"

    # -sn = host discovery only.
    # No port scanning.
    nmap -sn "$NETWORK" 2>/dev/null |
    awk '
        /^Nmap scan report for / {

            hostname="-"
            ip=""

            line=$0
            sub(/^Nmap scan report for /, "", line)

            if (line ~ /\([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\)$/) {

                hostname=line
                sub(/ \([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\)$/, "", hostname)

                ip=line
                sub(/^.*\(/, "", ip)
                sub(/\)$/, "", ip)

            } else {

                ip=line
                hostname="-"
            }
        }

        /^MAC Address:/ {

            mac=$3

            if (ip != "") {
                print ip "|" mac "|" hostname
                ip=""
            }
        }

        /^Nmap scan report for / && ip != "" {
            # Output may not contain MAC for the local machine.
        }

        END {
            if (ip != "") {
                print ip "|-|" hostname
            }
        }
    '
}

# ============================================================
# Read MAC address
# ============================================================

get_mac() {

    IP="$1"
    MAC="-"

    case "$PLATFORM" in

        windows)

            MAC="$(
                arp -a "$IP" 2>/dev/null |
                awk -v ip="$IP" '
                    $1 == ip {
                        print $2
                        exit
                    }
                '
            )"
            ;;

        linux)

            if command_exists ip; then

                MAC="$(
                    ip neigh show "$IP" 2>/dev/null |
                    awk '
                        {
                            for (i=1; i<=NF; i++) {
                                if ($i=="lladdr") {
                                    print $(i+1)
                                    exit
                                }
                            }
                        }
                    '
                )"

            else

                MAC="$(
                    arp -n "$IP" 2>/dev/null |
                    awk '
                        /([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}/ {
                            for(i=1;i<=NF;i++)
                                if($i ~ /:/) {
                                    print $i
                                    exit
                                }
                        }
                    '
                )"
            fi
            ;;

        macos)

            MAC="$(
                arp -n "$IP" 2>/dev/null |
                awk '
                    {
                        for(i=1;i<=NF;i++) {
                            if($i ~ /:/) {
                                print $i
                                exit
                            }
                        }
                    }
                '
            )"
            ;;
    esac

    [ -n "$MAC" ] || MAC="-"

    printf '%s' "$MAC"
}

# ============================================================
# Resolve hostname
# ============================================================

get_hostname() {

    IP="$1"
    NAME=""

    if command_exists nslookup; then

        NAME="$(
            nslookup "$IP" 2>/dev/null |
            awk '
                /name =/ {
                    print $NF
                    exit
                }

                /^Name:/ {
                    print $2
                    exit
                }
            ' |
            sed 's/\.$//'
        )"
    fi

    # Windows NetBIOS fallback
    if [ -z "$NAME" ] &&
       [ "$PLATFORM" = "windows" ] &&
       command_exists nbtstat; then

        NAME="$(
            nbtstat -A "$IP" 2>/dev/null |
            awk '
                /<00>/ && /UNIQUE/ {
                    print $1
                    exit
                }
            ' |
            tr -d '\r'
        )"
    fi

    # getent fallback
    if [ -z "$NAME" ] && command_exists getent; then

        NAME="$(
            getent hosts "$IP" 2>/dev/null |
            awk '{print $2; exit}'
        )"
    fi

    [ -n "$NAME" ] || NAME="-"

    printf '%s' "$NAME"
}

# ============================================================
# Native scan
# ============================================================

scan_native() {

    populate_neighbors

    sort -u "$PING_FILE" |
    while read -r IP; do

        [ -n "$IP" ] || continue

        MAC="$(get_mac "$IP")"
        HOSTNAME="$(get_hostname "$IP")"

        printf '%s|%s|%s\n' \
            "$IP" \
            "$MAC" \
            "$HOSTNAME"

    done
}

# ============================================================
# Full scan
# ============================================================

scan_network() {

    clear_screen

    printf "${BOLD}LAN / Wi-Fi Device Scanner${RESET}\n"
    printf "Controller : %s\n" "$PLATFORM"
    printf "Local IP   : %s\n" "$LOCAL_IP"
    printf "Network    : %s\n\n" "$NETWORK"

    : > "$SCAN_FILE"

    if command_exists nmap; then

        scan_nmap > "$SCAN_FILE"

        # Make sure the local machine appears.
        if ! grep -q "^${LOCAL_IP}|" "$SCAN_FILE" 2>/dev/null; then
            printf '%s|%s|%s\n' \
                "$LOCAL_IP" \
                "$(get_mac "$LOCAL_IP")" \
                "$(hostname 2>/dev/null || echo local-machine)" \
                >> "$SCAN_FILE"
        fi

    else

        printf "${YELLOW}"
        printf "nmap was not found. Using ping + ARP fallback.\n"
        printf "Installing nmap provides better discovery.\n"
        printf "${RESET}\n"

        scan_native > "$SCAN_FILE"
    fi

    sort -t'|' -k1,1V -u "$SCAN_FILE" \
        > "${SCAN_FILE}.sorted" 2>/dev/null ||
    sort -u "$SCAN_FILE" > "${SCAN_FILE}.sorted"

    mv "${SCAN_FILE}.sorted" "$SCAN_FILE"
}

# ============================================================
# Load scan into arrays
# ============================================================

IPS=()
MACS=()
HOSTS=()
SELECTED=()

load_devices() {

    IPS=()
    MACS=()
    HOSTS=()
    SELECTED=()

    while IFS='|' read -r IP MAC HOST; do

        [ -n "$IP" ] || continue

        IPS[${#IPS[@]}]="$IP"
        MACS[${#MACS[@]}]="${MAC:--}"
        HOSTS[${#HOSTS[@]}]="${HOST:--}"
        SELECTED[${#SELECTED[@]}]=0

    done < "$SCAN_FILE"
}

# ============================================================
# UI
# ============================================================

show_devices() {

    clear_screen

    printf "${BOLD}LAN / Wi-Fi Device Manager${RESET}\n\n"

    printf "Local IP : ${GREEN}%s${RESET}\n" "$LOCAL_IP"
    printf "Network  : %s\n" "$NETWORK"
    printf "Devices  : %s\n\n" "${#IPS[@]}"

    printf "%-5s %-5s %-16s %-20s %-32s\n" \
        "" "No." "IP Address" "MAC Address" "Hostname"

    printf '%s\n' \
        "--------------------------------------------------------------------------------"

    i=0

    while [ "$i" -lt "${#IPS[@]}" ]; do

        NUM=$((i + 1))

        if [ "${SELECTED[$i]}" -eq 1 ]; then
            MARK="[${CHECK}]"
        else
            MARK="[ ]"
        fi

        if [ "${IPS[$i]}" = "$LOCAL_IP" ]; then
            HOST_DISPLAY="${HOSTS[$i]} ${YELLOW}(THIS DEVICE)${RESET}"
        else
            HOST_DISPLAY="${HOSTS[$i]}"
        fi

        printf "%-14b %-5s %-16s %-20s %-32b\n" \
            "$MARK" \
            "$NUM" \
            "${IPS[$i]}" \
            "${MACS[$i]}" \
            "$HOST_DISPLAY"

        i=$((i + 1))
    done

    printf "\n${BOLD}Commands${RESET}\n"
    printf "  ${CYAN}2${RESET}       Toggle device 2\n"
    printf "  ${CYAN}2,4,7${RESET}   Toggle several devices\n"
    printf "  ${CYAN}a${RESET}       Select all remote devices\n"
    printf "  ${CYAN}n${RESET}       Clear selection\n"
    printf "  ${CYAN}r${RESET}       Rescan network\n"
    printf "  ${CYAN}x${RESET}       Shutdown selected devices\n"
    printf "  ${CYAN}q${RESET}       Quit\n"
}

# ============================================================
# Toggle selections
# ============================================================

toggle_device() {

    NUM="$1"

    case "$NUM" in
        ''|*[!0-9]*)
            return
            ;;
    esac

    INDEX=$((NUM - 1))

    if [ "$INDEX" -lt 0 ] ||
       [ "$INDEX" -ge "${#IPS[@]}" ]; then
        return
    fi

    # Prevent accidental shutdown of controller.
    if [ "${IPS[$INDEX]}" = "$LOCAL_IP" ]; then
        printf "\n${YELLOW}Skipping this device (%s).${RESET}\n" "$LOCAL_IP"
        sleep 1
        return
    fi

    if [ "${SELECTED[$INDEX]}" -eq 1 ]; then
        SELECTED[$INDEX]=0
    else
        SELECTED[$INDEX]=1
    fi
}

toggle_multiple() {

    INPUT="$1"

    OLD_IFS="$IFS"
    IFS=','

    for NUM in $INPUT; do
        toggle_device "$NUM"
    done

    IFS="$OLD_IFS"
}

select_all() {

    i=0

    while [ "$i" -lt "${#IPS[@]}" ]; do

        if [ "${IPS[$i]}" != "$LOCAL_IP" ]; then
            SELECTED[$i]=1
        fi

        i=$((i + 1))
    done
}

clear_selection() {

    i=0

    while [ "$i" -lt "${#SELECTED[@]}" ]; do
        SELECTED[$i]=0
        i=$((i + 1))
    done
}

# ============================================================
# Selected count
# ============================================================

selected_count() {

    COUNT=0
    i=0

    while [ "$i" -lt "${#SELECTED[@]}" ]; do

        if [ "${SELECTED[$i]}" -eq 1 ]; then
            COUNT=$((COUNT + 1))
        fi

        i=$((i + 1))
    done

    printf '%s' "$COUNT"
}

# ============================================================
# Shutdown via SSH
# ============================================================

shutdown_ssh() {

    IP="$1"
    USERNAME="$2"

    printf "Connecting via SSH..."

    # BatchMode prevents password prompts from being mixed together
    # when several devices are selected.
    #
    # Configure SSH keys beforehand for the cleanest operation.

    if ssh \
        -o ConnectTimeout=5 \
        -o BatchMode=yes \
        "${USERNAME}@${IP}" \
        'sudo -n shutdown -h now' \
        >/dev/null 2>&1
    then
        return 0
    fi

    return 1
}

# ============================================================
# Windows shutdown via PowerShell Remoting
# ============================================================

shutdown_windows() {

    IP="$1"

    if [ "$PLATFORM" != "windows" ]; then
        return 1
    fi

    if ! command_exists powershell.exe; then
        return 1
    fi

    powershell.exe -NoProfile -Command \
        "\$ErrorActionPreference='Stop';
         Invoke-Command \
            -ComputerName '$IP' \
            -ScriptBlock {
                Stop-Computer -Force
            }" \
        >/dev/null 2>&1
}

# ============================================================
# Execute shutdown
# ============================================================

execute_shutdown() {

    COUNT="$(selected_count)"

    if [ "$COUNT" -eq 0 ]; then

        printf "\n${YELLOW}No devices selected.${RESET}\n"
        sleep 1
        return
    fi

    clear_screen

    printf "${RED}${BOLD}"
    printf "REMOTE SHUTDOWN\n"
    printf "${RESET}\n"

    printf "The following %s device(s) are selected:\n\n" "$COUNT"

    i=0

    while [ "$i" -lt "${#IPS[@]}" ]; do

        if [ "${SELECTED[$i]}" -eq 1 ]; then

            printf "  [%s] %-16s %-25s %s\n" \
                "$CHECK" \
                "${IPS[$i]}" \
                "${HOSTS[$i]}" \
                "${MACS[$i]}"
        fi

        i=$((i + 1))
    done

    printf "\n"
    printf "${RED}These computers will be asked to shut down.${RESET}\n\n"

    printf "Type ${BOLD}SHUTDOWN${RESET} to confirm: "
    read -r CONFIRM

    if [ "$CONFIRM" != "SHUTDOWN" ]; then
        printf "\nCancelled.\n"
        sleep 1
        return
    fi

    printf "\nShutdown method:\n\n"
    printf "  1) SSH - Linux/macOS\n"

    if [ "$PLATFORM" = "windows" ]; then
        printf "  2) PowerShell Remoting - Windows\n"
    else
        printf "  2) PowerShell Remoting - Windows (requires Windows controller)\n"
    fi

    printf "  3) Cancel\n\n"

    printf "Select method: "
    read -r METHOD

    case "$METHOD" in

        1)
            printf "SSH username: "
            read -r SSH_USER

            if [ -z "$SSH_USER" ]; then
                printf "${RED}Username cannot be empty.${RESET}\n"
                pause
                return
            fi
            ;;

        2)
            if [ "$PLATFORM" != "windows" ]; then
                printf "\n${RED}PowerShell remoting requires a Windows controller.${RESET}\n"
                pause
                return
            fi
            ;;

        *)
            printf "\nCancelled.\n"
            sleep 1
            return
            ;;
    esac

    printf "\n${BOLD}Execution Results${RESET}\n"
    printf '%s\n' \
        "---------------------------------------------------------------"

    SUCCESS=0
    FAILED=0

    i=0

    while [ "$i" -lt "${#IPS[@]}" ]; do

        if [ "${SELECTED[$i]}" -eq 1 ]; then

            IP="${IPS[$i]}"
            HOST="${HOSTS[$i]}"

            printf "%-16s %-25s " "$IP" "$HOST"

            RESULT=1

            case "$METHOD" in

                1)
                    if shutdown_ssh "$IP" "$SSH_USER"; then
                        RESULT=0
                    fi
                    ;;

                2)
                    if shutdown_windows "$IP"; then
                        RESULT=0
                    fi
                    ;;
            esac

            if [ "$RESULT" -eq 0 ]; then

                printf "${GREEN}[✓] shutdown requested${RESET}\n"
                SUCCESS=$((SUCCESS + 1))

            else

                printf "${RED}[X] failed / unauthorized${RESET}\n"
                FAILED=$((FAILED + 1))
            fi
        fi

        i=$((i + 1))
    done

    printf '%s\n' \
        "---------------------------------------------------------------"

    printf "\nSuccess : ${GREEN}%s${RESET}\n" "$SUCCESS"
    printf "Failed  : ${RED}%s${RESET}\n" "$FAILED"

    printf "\nA failure normally means remote management, SSH keys,"
    printf "\npermissions, firewall rules, or sudo rights are not configured.\n"

    pause
}

# ============================================================
# Startup
# ============================================================

clear_screen

printf "${BOLD}Network Shutdown Manager${RESET}\n\n"

if ! get_local_ip; then

    printf "${RED}"
    printf "Unable to determine the local IPv4 address."
    printf "${RESET}\n"

    printf "\nMake sure Wi-Fi or Ethernet is connected.\n"
    exit 1
fi

get_subnet

scan_network
load_devices

if [ "${#IPS[@]}" -eq 0 ]; then

    printf "\n${RED}No devices were discovered.${RESET}\n"
    exit 1
fi

# ============================================================
# Main menu
# ============================================================

while true; do

    show_devices

    printf "\nSelection: "
    read -r INPUT

    case "$INPUT" in

        q|Q)
            printf "\nExiting.\n"
            exit 0
            ;;

        a|A)
            select_all
            ;;

        n|N)
            clear_selection
            ;;

        r|R)
            scan_network
            load_devices
            ;;

        x|X)
            execute_shutdown
            ;;

        *)
            toggle_multiple "$INPUT"
            ;;
    esac
done