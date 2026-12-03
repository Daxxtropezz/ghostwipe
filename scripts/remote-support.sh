#!/usr/bin/env bash
#
# Network Remote Support Tool
#
# Compatible with:
#   - Linux Bash
#   - macOS Bash
#   - macOS Zsh (run: zsh remote-support.sh)
#   - Windows Git Bash / MINGW64
#
# Features:
#   - Detect local IPv4/subnet
#   - Scan local subnet
#   - Resolve host/device names where possible
#   - Check SSH port 22
#   - SSH remote shell
#   - SFTP file transfer
#   - Manual IP/hostname option
#
# Use only on networks/devices you are authorized to support.

# ------------------------------------------------------------
# Configuration
# ------------------------------------------------------------

SSH_PORT=22
CONNECT_TIMEOUT=1
MAX_HOSTS=254

# ------------------------------------------------------------
# Colors
# ------------------------------------------------------------

if [ -t 1 ]; then
    RED='\033[0;31m'
    GREEN='\033[0;32m'
    YELLOW='\033[1;33m'
    BLUE='\033[0;34m'
    CYAN='\033[0;36m'
    BOLD='\033[1m'
    RESET='\033[0m'
else
    RED=''
    GREEN=''
    YELLOW=''
    BLUE=''
    CYAN=''
    BOLD=''
    RESET=''
fi

# ------------------------------------------------------------
# Temporary files
# ------------------------------------------------------------

TMP_BASE="${TMPDIR:-/tmp}"
SCAN_FILE="$TMP_BASE/remote_support_scan_$$.txt"

cleanup() {
    rm -f "$SCAN_FILE" 2>/dev/null
}

trap cleanup EXIT INT TERM

# ------------------------------------------------------------
# Helpers
# ------------------------------------------------------------

pause() {
    printf "\nPress Enter to continue..."
    read -r _
}

clear_screen() {
    command -v clear >/dev/null 2>&1 && clear
}

command_exists() {
    command -v "$1" >/dev/null 2>&1
}

print_header() {
    clear_screen

    printf "${CYAN}${BOLD}"
    printf '%s\n' "============================================================"
    printf '%s\n' "                 NETWORK REMOTE SUPPORT"
    printf '%s\n' "============================================================"
    printf "${RESET}\n"
}

detect_os() {
    case "$(uname -s 2>/dev/null)" in
        MINGW*|MSYS*|CYGWIN*)
            echo "windows"
            ;;
        Darwin*)
            echo "macos"
            ;;
        Linux*)
            echo "linux"
            ;;
        *)
            echo "unix"
            ;;
    esac
}

OS_TYPE="$(detect_os)"

# ------------------------------------------------------------
# Get local IPv4
# ------------------------------------------------------------

get_local_ip() {
    local ip=""

    case "$OS_TYPE" in

        windows)
            if command_exists ipconfig; then
                ip="$(
                    ipconfig 2>/dev/null |
                    awk '
                        /IPv4 Address|IPv4-Adresse|IPv4 Address\./ {
                            gsub(/\r/, "", $0)
                            split($0,a,":")
                            gsub(/^[ \t]+|[ \t]+$/, "", a[2])

                            if (
                                a[2] !~ /^127\./ &&
                                a[2] !~ /^169\.254\./
                            ) {
                                print a[2]
                                exit
                            }
                        }
                    '
                )"
            fi
            ;;

        macos)
            if command_exists route; then
                interface="$(
                    route -n get default 2>/dev/null |
                    awk '/interface:/ {print $2; exit}'
                )"

                if [ -n "$interface" ] && command_exists ipconfig; then
                    ip="$(ipconfig getifaddr "$interface" 2>/dev/null)"
                fi
            fi
            ;;

        linux|unix)
            if command_exists ip; then
                ip="$(
                    ip -4 route get 1.1.1.1 2>/dev/null |
                    awk '
                        {
                            for (i=1; i<=NF; i++) {
                                if ($i == "src") {
                                    print $(i+1)
                                    exit
                                }
                            }
                        }
                    '
                )"
            fi

            if [ -z "$ip" ] && command_exists hostname; then
                ip="$(
                    hostname -I 2>/dev/null |
                    awk '{print $1}'
                )"
            fi
            ;;
    esac

    printf '%s' "$ip"
}

# ------------------------------------------------------------
# Determine /24 prefix
#
# Portable fallback.
# Example:
#
#   192.168.1.25
#
# becomes:
#
#   192.168.1
#
# ------------------------------------------------------------

get_network_prefix() {
    printf '%s' "$1" | awk -F. '{print $1"."$2"."$3}'
}

# ------------------------------------------------------------
# Ping host
# ------------------------------------------------------------

ping_host() {
    local ip="$1"

    case "$OS_TYPE" in
        windows)
            ping -n 1 -w 300 "$ip" >/dev/null 2>&1
            ;;
        *)
            ping -c 1 -W 1 "$ip" >/dev/null 2>&1
            ;;
    esac
}

# ------------------------------------------------------------
# Resolve hostname
# ------------------------------------------------------------

resolve_hostname() {
    local ip="$1"
    local name=""

    # Try getent first
    if command_exists getent; then
        name="$(
            getent hosts "$ip" 2>/dev/null |
            awk 'NR==1 {print $2}'
        )"
    fi

    # Try host
    if [ -z "$name" ] && command_exists host; then
        name="$(
            host "$ip" 2>/dev/null |
            awk '/pointer/ {print $NF; exit}' |
            sed 's/\.$//'
        )"
    fi

    # Try nslookup
    if [ -z "$name" ] && command_exists nslookup; then
        name="$(
            nslookup "$ip" 2>/dev/null |
            awk '
                /^Name:/ {
                    print $2
                    exit
                }
                /name =/ {
                    print $NF
                    exit
                }
            ' |
            sed 's/\.$//'
        )"
    fi

    # Windows NetBIOS name
    if [ -z "$name" ] && [ "$OS_TYPE" = "windows" ]; then
        if command_exists nbtstat; then
            name="$(
                nbtstat -A "$ip" 2>/dev/null |
                awk '
                    /<00>/ && /UNIQUE/ {
                        print $1
                        exit
                    }
                '
            )"
        fi
    fi

    if [ -z "$name" ]; then
        name="-"
    fi

    printf '%s' "$name"
}

# ------------------------------------------------------------
# Check TCP port
# ------------------------------------------------------------

check_port() {
    local host="$1"
    local port="$2"

    # netcat
    if command_exists nc; then
        nc -z -w "$CONNECT_TIMEOUT" "$host" "$port" \
            >/dev/null 2>&1
        return $?
    fi

    # Bash /dev/tcp fallback
    if [ -n "${BASH_VERSION:-}" ]; then
        (
            exec 3<>"/dev/tcp/$host/$port"
        ) >/dev/null 2>&1

        return $?
    fi

    # PowerShell fallback on Windows
    if [ "$OS_TYPE" = "windows" ] && command_exists powershell.exe; then
        powershell.exe -NoProfile -Command \
            "\$c = New-Object Net.Sockets.TcpClient; \
             try { \
               \$r = \$c.BeginConnect('$host',$port,\$null,\$null); \
               if (\$r.AsyncWaitHandle.WaitOne(700)) { \
                   \$c.EndConnect(\$r); exit 0 \
               } \
             } catch {} \
             finally { \$c.Close() }; \
             exit 1" \
             >/dev/null 2>&1

        return $?
    fi

    return 1
}

# ------------------------------------------------------------
# Scan one host
# ------------------------------------------------------------

scan_host() {
    local ip="$1"

    if ping_host "$ip"; then
        printf '%s\n' "$ip"
    else
        # Some machines block ICMP but SSH may still be available.
        if check_port "$ip" "$SSH_PORT"; then
            printf '%s\n' "$ip"
        fi
    fi
}

# ------------------------------------------------------------
# Network scan
# ------------------------------------------------------------

scan_network() {
    local local_ip="$1"
    local prefix
    local i

    prefix="$(get_network_prefix "$local_ip")"

    : > "$SCAN_FILE"

    printf "\n${CYAN}Scanning:${RESET} %s.0/24\n" "$prefix"
    printf "Searching for active devices...\n\n"

    #
    # Scan in small parallel batches.
    #

    i=1

    while [ "$i" -le "$MAX_HOSTS" ]; do

        batch_end=$((i + 19))

        if [ "$batch_end" -gt "$MAX_HOSTS" ]; then
            batch_end="$MAX_HOSTS"
        fi

        j="$i"

        while [ "$j" -le "$batch_end" ]; do
            scan_host "$prefix.$j" >> "$SCAN_FILE" &
            j=$((j + 1))
        done

        wait

        printf "Scanned %3d / %3d\r" "$batch_end" "$MAX_HOSTS"

        i=$((batch_end + 1))
    done

    printf "\n"

    #
    # Remove duplicates and sort.
    #

    if [ -s "$SCAN_FILE" ]; then
        sort -u -t. \
            -k1,1n \
            -k2,2n \
            -k3,3n \
            -k4,4n \
            "$SCAN_FILE" > "$SCAN_FILE.tmp"

        mv "$SCAN_FILE.tmp" "$SCAN_FILE"
    fi
}

# ------------------------------------------------------------
# Display discovered devices
# ------------------------------------------------------------

show_devices() {
    local count=0
    local ip
    local hostname
    local ssh_status

    DEVICE_IPS=""

    printf "\n"
    printf "${BOLD}%-5s %-16s %-32s %-10s${RESET}\n" \
        "NO." "IP ADDRESS" "HOSTNAME / DEVICE" "SSH"

    printf '%s\n' \
        "--------------------------------------------------------------------"

    while IFS= read -r ip; do

        [ -z "$ip" ] && continue

        count=$((count + 1))

        hostname="$(resolve_hostname "$ip")"

        if check_port "$ip" "$SSH_PORT"; then
            ssh_status="OPEN"
        else
            ssh_status="CLOSED"
        fi

        printf "%-5s %-16s %-32s " \
            "$count" \
            "$ip" \
            "$hostname"

        if [ "$ssh_status" = "OPEN" ]; then
            printf "${GREEN}%-10s${RESET}\n" "$ssh_status"
        else
            printf "${YELLOW}%-10s${RESET}\n" "$ssh_status"
        fi

        DEVICE_IPS="${DEVICE_IPS}${ip}
"

    done < "$SCAN_FILE"

    printf '%s\n' \
        "--------------------------------------------------------------------"

    DEVICE_COUNT="$count"

    if [ "$count" -eq 0 ]; then
        printf "${YELLOW}No active devices discovered.${RESET}\n"
    fi
}

# ------------------------------------------------------------
# Get IP from menu number
# ------------------------------------------------------------

get_ip_by_number() {
    local number="$1"

    printf '%s' "$DEVICE_IPS" |
        sed -n "${number}p"
}

# ------------------------------------------------------------
# Select target
# ------------------------------------------------------------

select_target() {
    local choice
    local target

    while true; do

        printf "\n"
        printf "Select target number\n"
        printf "M = Manual IP / hostname\n"
        printf "R = Rescan\n"
        printf "B = Back\n\n"

        printf "Target: "
        read -r choice

        case "$choice" in

            [Mm])
                printf "IP / hostname: "
                read -r target

                if [ -n "$target" ]; then
                    SELECTED_TARGET="$target"
                    return 0
                fi
                ;;

            [Rr])
                return 2
                ;;

            [Bb])
                return 1
                ;;

            *)
                case "$choice" in
                    ''|*[!0-9]*)
                        printf "${RED}Invalid selection.${RESET}\n"
                        ;;
                    *)
                        if [ "$choice" -ge 1 ] 2>/dev/null &&
                           [ "$choice" -le "$DEVICE_COUNT" ] 2>/dev/null
                        then
                            target="$(get_ip_by_number "$choice")"

                            if [ -n "$target" ]; then
                                SELECTED_TARGET="$target"
                                return 0
                            fi
                        fi

                        printf "${RED}Invalid target number.${RESET}\n"
                        ;;
                esac
                ;;
        esac

    done
}

# ------------------------------------------------------------
# Ask SSH username
# ------------------------------------------------------------

get_username() {
    local username

    printf "\nSSH username: "
    read -r username

    if [ -z "$username" ]; then
        return 1
    fi

    SELECTED_USER="$username"

    return 0
}

# ------------------------------------------------------------
# SSH
# ------------------------------------------------------------

ssh_connect() {
    local target="$1"

    if ! command_exists ssh; then
        printf "${RED}ssh command was not found.${RESET}\n"
        pause
        return
    fi

    if ! get_username; then
        printf "${RED}Username is required.${RESET}\n"
        pause
        return
    fi

    printf "\n"
    printf "${GREEN}Connecting via SSH...${RESET}\n"
    printf "Target : %s\n" "$target"
    printf "User   : %s\n\n" "$SELECTED_USER"

    ssh \
        -p "$SSH_PORT" \
        -o ConnectTimeout=10 \
        "$SELECTED_USER@$target"

    pause
}

# ------------------------------------------------------------
# SFTP
# ------------------------------------------------------------

sftp_connect() {
    local target="$1"

    if ! command_exists sftp; then
        printf "${RED}sftp command was not found.${RESET}\n"
        pause
        return
    fi

    if ! get_username; then
        printf "${RED}Username is required.${RESET}\n"
        pause
        return
    fi

    printf "\n"
    printf "${GREEN}Starting SFTP...${RESET}\n"
    printf "Target : %s\n" "$target"
    printf "User   : %s\n\n" "$SELECTED_USER"

    printf "Useful SFTP commands:\n"
    printf "  ls              Remote files\n"
    printf "  lls             Local files\n"
    printf "  pwd             Remote directory\n"
    printf "  lpwd            Local directory\n"
    printf "  get file.zip    Download file\n"
    printf "  put file.zip    Upload file\n"
    printf "  get -r folder   Download folder\n"
    printf "  put -r folder   Upload folder\n"
    printf "  exit            Disconnect\n\n"

    sftp \
        -P "$SSH_PORT" \
        -o ConnectTimeout=10 \
        "$SELECTED_USER@$target"

    pause
}

# ------------------------------------------------------------
# Main remote workflow
# ------------------------------------------------------------

remote_menu() {
    local mode="$1"
    local local_ip

    local_ip="$(get_local_ip)"

    if [ -z "$local_ip" ]; then
        print_header

        printf "${RED}Unable to automatically detect local IPv4.${RESET}\n\n"
        printf "You can still enter a target manually.\n"

        SELECTED_TARGET=""

        printf "\nTarget IP / hostname: "
        read -r SELECTED_TARGET

        [ -z "$SELECTED_TARGET" ] && return

        if [ "$mode" = "ssh" ]; then
            ssh_connect "$SELECTED_TARGET"
        else
            sftp_connect "$SELECTED_TARGET"
        fi

        return
    fi

    while true; do

        print_header

        printf "Mode       : ${GREEN}%s${RESET}\n" \
            "$(printf '%s' "$mode" | tr '[:lower:]' '[:upper:]')"

        printf "System     : %s\n" "$OS_TYPE"
        printf "Local IPv4 : %s\n" "$local_ip"
        printf "SSH Port   : %s\n" "$SSH_PORT"

        scan_network "$local_ip"

        printf "\nResolving device information...\n"

        show_devices

        select_target
        result=$?

        case "$result" in

            0)
                if [ "$mode" = "ssh" ]; then
                    ssh_connect "$SELECTED_TARGET"
                else
                    sftp_connect "$SELECTED_TARGET"
                fi
                return
                ;;

            1)
                return
                ;;

            2)
                continue
                ;;
        esac
    done
}

# ------------------------------------------------------------
# Main Menu
# ------------------------------------------------------------

main_menu() {

    while true; do

        print_header

        printf "Select remote support mode:\n\n"

        printf "  ${GREEN}1)${RESET} SSH Remote Shell\n"
        printf "     Diagnose errors, inspect logs, run commands, etc.\n\n"

        printf "  ${GREEN}2)${RESET} SFTP File Transfer\n"
        printf "     Upload/download files and folders.\n\n"

        printf "  ${GREEN}3)${RESET} Exit\n\n"

        printf "Selection: "
        read -r choice

        case "$choice" in

            1)
                remote_menu "ssh"
                ;;

            2)
                remote_menu "sftp"
                ;;

            3)
                printf "\nGoodbye.\n"
                exit 0
                ;;

            *)
                printf "\n${RED}Invalid selection.${RESET}\n"
                sleep 1
                ;;
        esac
    done
}

main_menu