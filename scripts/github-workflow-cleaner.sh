#!/usr/bin/env bash

set -euo pipefail

# ============================================================
# GitHub Actions Workflow Run Cleanup
#
# Deletes workflow runs created ON or BEFORE a target date.
#
# Requirements:
#   - GitHub CLI (gh)
#   - Authenticated with: gh auth login
#
# Example:
#   chmod +x cleanup-gh-runs.sh
#   ./cleanup-gh-runs.sh
# ============================================================

# -----------------------------
# Colors
# -----------------------------
RED="\033[0;31m"
GREEN="\033[0;32m"
YELLOW="\033[0;33m"
CYAN="\033[0;36m"
BOLD="\033[1m"
RESET="\033[0m"

# -----------------------------
# Check GitHub CLI
# -----------------------------
if ! command -v gh >/dev/null 2>&1; then
    echo -e "${RED}ERROR: GitHub CLI (gh) is not installed.${RESET}"
    exit 1
fi

# -----------------------------
# Check authentication
# -----------------------------
if ! gh auth status >/dev/null 2>&1; then
    echo -e "${RED}ERROR: You are not logged in to GitHub CLI.${RESET}"
    echo "Running command:"
    echo "  gh auth login"
    gh auth login
fi

# -----------------------------
# Get currently logged-in user
# -----------------------------
CURRENT_USER=$(gh api user --jq '.login')

echo
echo -e "${BOLD}GitHub Actions Run Cleanup${RESET}"
echo "========================================"
echo -e "Logged in as: ${CYAN}${CURRENT_USER}${RESET}"
echo

# -----------------------------
# Owner
# -----------------------------
read -rp "Repository owner [$CURRENT_USER]: " OWNER
OWNER="${OWNER:-$CURRENT_USER}"

# -----------------------------
# Repository
# -----------------------------
while true; do
    read -rp "Repository name: " REPO

    if [[ -z "$REPO" ]]; then
        echo -e "${RED}Repository name cannot be empty.${RESET}"
        continue
    fi

    if gh repo view "$OWNER/$REPO" >/dev/null 2>&1; then
        break
    fi

    echo -e "${RED}Repository '$OWNER/$REPO' was not found or you do not have access.${RESET}"
done

# -----------------------------
# Get latest workflow run
# -----------------------------
echo
echo -e "${CYAN}Checking latest workflow run...${RESET}"

LATEST_RUN_DATE=$(
    gh run list \
        --repo "$OWNER/$REPO" \
        --limit 1 \
        --json createdAt \
        --jq '.[0].createdAt[0:10] // empty'
)

if [[ -z "$LATEST_RUN_DATE" ]]; then
    echo
    echo -e "${YELLOW}No workflow runs were found in ${OWNER}/${REPO}.${RESET}"
    exit 0
fi

LATEST_RUN_ID=$(
    gh run list \
        --repo "$OWNER/$REPO" \
        --limit 1 \
        --json databaseId \
        --jq '.[0].databaseId // empty'
)

LATEST_RUN_WORKFLOW=$(
    gh run list \
        --repo "$OWNER/$REPO" \
        --limit 1 \
        --json workflowName \
        --jq '.[0].workflowName // "Unknown"'
)

LATEST_RUN_TITLE=$(
    gh run list \
        --repo "$OWNER/$REPO" \
        --limit 1 \
        --json displayTitle \
        --jq '.[0].displayTitle // "Unknown"'
)

LATEST_RUN_STATUS=$(
    gh run list \
        --repo "$OWNER/$REPO" \
        --limit 1 \
        --json status,conclusion \
        --jq '.[0] | if .conclusion != "" then .conclusion else .status end'
)

echo
echo "========================================"
echo -e "${BOLD}Latest Workflow Run${RESET}"
echo "========================================"
echo -e "Date       : ${GREEN}${LATEST_RUN_DATE}${RESET}"
echo -e "Workflow   : ${LATEST_RUN_WORKFLOW}"
echo -e "Title      : ${LATEST_RUN_TITLE}"
echo -e "Status     : ${LATEST_RUN_STATUS}"
echo -e "Run ID     : ${LATEST_RUN_ID}"
echo

# -----------------------------
# Date / Limit / Confirmation loop
# -----------------------------
while true; do

    # -----------------------------
    # Target date
    # -----------------------------
    while true; do
        read -rp "Delete workflow runs created on or before date (YYYY-MM-DD) [$LATEST_RUN_DATE]: " TARGET_DATE

        # Default to latest workflow run date
        TARGET_DATE="${TARGET_DATE:-$LATEST_RUN_DATE}"

        # Remove invisible CR characters
        TARGET_DATE="${TARGET_DATE//$'\r'/}"

        # Remove leading/trailing whitespace
        TARGET_DATE="$(printf '%s' "$TARGET_DATE" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"

        # Validate format
        if [[ ! "$TARGET_DATE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
            echo -e "${RED}Invalid date format.${RESET}"
            echo -e "Expected format: ${YELLOW}YYYY-MM-DD${RESET}"
            echo -e "Example        : ${LATEST_RUN_DATE}"
            continue
        fi

        # -----------------------------
        # Validate actual calendar date
        # -----------------------------
        DATE_VALID=false

        # GNU date - Linux / Git Bash
        if date -d "$TARGET_DATE" "+%Y-%m-%d" >/dev/null 2>&1; then
            DATE_VALID=true

        # BSD date - macOS
        elif date -j -f "%Y-%m-%d" "$TARGET_DATE" "+%Y-%m-%d" >/dev/null 2>&1; then
            DATE_VALID=true
        fi

        if [[ "$DATE_VALID" != true ]]; then
            echo -e "${RED}Invalid calendar date: ${TARGET_DATE}${RESET}"
            continue
        fi

        break
    done

    # -----------------------------
    # Limit
    # -----------------------------
    while true; do
        read -rp "Maximum number of runs to scan [100-500] (default: 100): " LIMIT

        LIMIT="${LIMIT:-100}"

        # Remove CR / whitespace
        LIMIT="${LIMIT//$'\r'/}"
        LIMIT="$(printf '%s' "$LIMIT" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"

        if [[ "$LIMIT" =~ ^[0-9]+$ ]] &&
           (( LIMIT >= 100 && LIMIT <= 500 )); then
            break
        fi

        echo -e "${RED}Limit must be between 100 and 500.${RESET}"
    done

    echo
    echo -e "${CYAN}Searching workflow runs...${RESET}"

    # -----------------------------
    # Fetch matching runs
    # -----------------------------
    mapfile -t RUN_IDS < <(
        gh run list \
            --repo "$OWNER/$REPO" \
            --limit "$LIMIT" \
            --json databaseId,createdAt \
            --jq ".[] |
                  select(.createdAt[0:10] <= \"$TARGET_DATE\") |
                  .databaseId"
    )

    TOTAL=${#RUN_IDS[@]}

    # -----------------------------
    # Nothing found
    # -----------------------------
    if (( TOTAL == 0 )); then
        echo
        echo -e "${YELLOW}No workflow runs found on or before ${TARGET_DATE}.${RESET}"
        echo

        while true; do
            read -rp "Type BACK to change the date/limit or EXIT to quit: " EMPTY_ACTION

            EMPTY_ACTION="${EMPTY_ACTION//$'\r'/}"

            case "${EMPTY_ACTION^^}" in
                BACK)
                    break
                    ;;

                EXIT)
                    exit 0
                    ;;

                *)
                    echo -e "${RED}Please type BACK or EXIT.${RESET}"
                    ;;
            esac
        done

        continue
    fi

    # -----------------------------
    # Get oldest/newest matching date
    # -----------------------------
    MATCHING_DATES=$(
        gh run list \
            --repo "$OWNER/$REPO" \
            --limit "$LIMIT" \
            --json createdAt \
            --jq ".[] |
                  select(.createdAt[0:10] <= \"$TARGET_DATE\") |
                  .createdAt[0:10]"
    )

    NEWEST_MATCH=$(printf '%s\n' "$MATCHING_DATES" | head -n 1)
    OLDEST_MATCH=$(printf '%s\n' "$MATCHING_DATES" | tail -n 1)

    # -----------------------------
    # Summary
    # -----------------------------
    echo
    echo "========================================"
    echo -e "${BOLD}Deletion Summary${RESET}"
    echo "========================================"
    echo -e "Repository   : ${CYAN}${OWNER}/${REPO}${RESET}"
    echo -e "Target date  : ${YELLOW}${TARGET_DATE}${RESET}"
    echo -e "Newest match : ${NEWEST_MATCH}"
    echo -e "Oldest match : ${OLDEST_MATCH}"
    echo -e "Scan limit   : ${LIMIT}"
    echo -e "Runs found   : ${RED}${TOTAL}${RESET}"
    echo
    echo -e "${RED}${BOLD}WARNING:${RESET} This will permanently delete these workflow runs."
    echo

    # -----------------------------
    # Confirmation
    # -----------------------------
    while true; do
        read -rp "Type DELETE to continue or BACK to modify: " CONFIRM

        # Remove Windows CR
        CONFIRM="${CONFIRM//$'\r'/}"

        case "${CONFIRM^^}" in
            DELETE)
                # Break confirmation loop AND outer configuration loop.
                break 2
                ;;

            BACK)
                echo
                echo -e "${YELLOW}Returning to date and limit selection...${RESET}"
                break
                ;;

            *)
                echo -e "${RED}Please type DELETE or BACK.${RESET}"
                ;;
        esac
    done
done

echo
echo -e "${CYAN}Deleting workflow runs...${RESET}"
echo

# -----------------------------
# Delete with percentage progress
# -----------------------------
CURRENT=0
SUCCESS=0
FAILED=0

for ID in "${RUN_IDS[@]}"; do

    ((CURRENT += 1))

    PERCENT=$(( CURRENT * 100 / TOTAL ))

    printf "\r[%3d%%] Deleting run %-12s (%d/%d)" \
        "$PERCENT" \
        "$ID" \
        "$CURRENT" \
        "$TOTAL"

    if gh api \
        "repos/$OWNER/$REPO/actions/runs/$ID" \
        --method DELETE \
        >/dev/null 2>&1; then

        ((SUCCESS += 1))
    else
        ((FAILED += 1))
    fi

done

printf "\n"

# Result
# -----------------------------
echo
echo "========================================"
echo -e "${BOLD}Cleanup Complete${RESET}"
echo "========================================"
echo -e "Repository : ${CYAN}${OWNER}/${REPO}${RESET}"
echo -e "Target date: ${TARGET_DATE}"
echo -e "Processed  : ${TOTAL}"
echo -e "Deleted    : ${GREEN}${SUCCESS}${RESET}"

if (( FAILED > 0 )); then
    echo -e "Failed     : ${RED}${FAILED}${RESET}"
else
    echo -e "Failed     : ${GREEN}0${RESET}"
fi

echo

# -----------------------------
# Logout confirmation
# -----------------------------
read -rp "Do you want to logout [Y/n]? " LOGOUT_CONFIRM
LOGOUT_CONFIRM="${LOGOUT_CONFIRM:-Y}"

if [[ "$LOGOUT_CONFIRM" =~ ^[Yy]$ ]]; then
    echo
    echo -e "${CYAN}Logging out from GitHub CLI...${RESET}"

    gh auth logout --hostname github.com

    echo -e "${GREEN}Successfully logged out.${RESET}"
else
    echo
    echo -e "${YELLOW}Remaining logged in to GitHub CLI.${RESET}"
fi

echo