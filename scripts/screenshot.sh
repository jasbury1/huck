#!/bin/bash
#
# Takes App Store-ready screenshots of a booted iOS Simulator.
#
# Usage:
#   scripts/screenshot.sh                        # one light and one dark screenshot
#   scripts/screenshot.sh --current              # one screenshot in the current appearance
#   scripts/screenshot.sh --device iPhone Duo    # pick a simulator by name or UDID
#   scripts/screenshot.sh --display 3            # pick a display, for iPhone Duo
#
# Which simulator: --device if given; otherwise the one used last, if it's
# still booted; otherwise the only one booted. With several booted and no
# history, you're asked to pick, and the choice is remembered.
#
# Which display: --display if given. A device with one display needs no choice.
# An iPhone Duo has two, so the one that's lit is used — the other one captures
# as solid black.
#
# Files are saved to distribution/screenshots/<simulator name>/ in the repo (for example
# distribution/screenshots/iPhone Duo/) as huck-light-<timestamp>.png,
# huck-dark-<timestamp>.png, or huck-<timestamp>.png (with --current).
# The status bar override and the Simulator's appearance are restored on exit.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
LAST_DEVICE_FILE="${XDG_CACHE_HOME:-$HOME/.cache}/huck/screenshot-last-device"

CURRENT_ONLY=false
DEVICE_QUERY=""
DISPLAY_ID=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --current)
            CURRENT_ONLY=true
            shift
            ;;
        --device)
            shift
            # Take every word up to the next flag, so an unquoted
            # `--device iPhone Duo` works.
            DEVICE_QUERY=""
            while [[ $# -gt 0 && "$1" != --* ]]; do
                DEVICE_QUERY="${DEVICE_QUERY:+$DEVICE_QUERY }$1"
                shift
            done
            if [[ -z "$DEVICE_QUERY" ]]; then
                echo "error: --device needs a simulator name or UDID." >&2
                exit 1
            fi
            ;;
        --display)
            if [[ $# -lt 2 ]]; then
                echo "error: --display needs a display number." >&2
                exit 1
            fi
            DISPLAY_ID="$2"
            shift 2
            ;;
        *)
            echo "error: unknown argument '$1'." >&2
            exit 1
            ;;
    esac
done

# Booted simulators, as parallel arrays. Lines look like
# "    iPhone 17 Pro (<UUID>) (Booted)"; the name can itself contain
# parentheses, e.g. "iPad (A16)".
UDIDS=()
NAMES=()
while IFS= read -r line; do
    UDIDS+=("$(sed -E 's/^ +.* \(([0-9A-Fa-f-]{36})\) \(Booted\).*$/\1/' <<<"$line")")
    NAMES+=("$(sed -E 's/^ +(.*) \([0-9A-Fa-f-]{36}\) \(Booted\).*$/\1/' <<<"$line")")
done < <(xcrun simctl list devices booted | grep "(Booted)" || true)

if [[ ${#UDIDS[@]} -eq 0 ]]; then
    echo "error: no booted simulator. Run Huck in a simulator first." >&2
    exit 1
fi

# Sets UDID and DEVICE_NAME to the booted simulator at index $1.
select_device() {
    UDID="${UDIDS[$1]}"
    DEVICE_NAME="${NAMES[$1]}"
}

UDID=""
DEVICE_NAME=""
if [[ -n "$DEVICE_QUERY" ]]; then
    for i in "${!UDIDS[@]}"; do
        if [[ "${NAMES[$i]}" == "$DEVICE_QUERY" || "${UDIDS[$i]}" == "$DEVICE_QUERY" ]]; then
            select_device "$i"
            break
        fi
    done
    if [[ -z "$UDID" ]]; then
        echo "error: no booted simulator matches '$DEVICE_QUERY'. Booted:" >&2
        printf '  %s\n' "${NAMES[@]}" >&2
        exit 1
    fi
elif [[ ${#UDIDS[@]} -eq 1 ]]; then
    select_device 0
else
    # Several booted: the one used last, if it's still among them.
    LAST_UDID="$(cat "$LAST_DEVICE_FILE" 2>/dev/null || true)"
    for i in "${!UDIDS[@]}"; do
        if [[ -n "$LAST_UDID" && "${UDIDS[$i]}" == "$LAST_UDID" ]]; then
            select_device "$i"
            break
        fi
    done
    if [[ -z "$UDID" ]]; then
        if [[ ! -t 0 ]]; then
            echo "error: several simulators are booted. Pick one with --device:" >&2
            printf '  %s\n' "${NAMES[@]}" >&2
            exit 1
        fi
        echo "Several simulators are booted. Which one?"
        PS3="Number: "
        select _ in "${NAMES[@]}"; do
            if [[ -n "${REPLY:-}" && "$REPLY" -ge 1 && "$REPLY" -le ${#UDIDS[@]} ]] 2>/dev/null; then
                select_device "$((REPLY - 1))"
                break
            fi
        done
    fi
fi

mkdir -p "$(dirname "$LAST_DEVICE_FILE")"
echo "$UDID" >"$LAST_DEVICE_FILE"

OUTPUT_DIR="$REPO_ROOT/distribution/screenshots/$DEVICE_NAME"
mkdir -p "$OUTPUT_DIR"
TEMP_DIR="$(mktemp -d)"

# Whether the screenshot $1 is black. It's shrunk to one pixel, which averages
# the whole image; only an unlit display averages to exactly zero.
is_black() {
    sips -z 1 1 -s format bmp "$1" --out "$TEMP_DIR/pixel.bmp" >/dev/null
    [[ "$(tail -c 4 "$TEMP_DIR/pixel.bmp" | xxd -p | cut -c1-6)" == "000000" ]]
}

# The display to capture, or empty for a device that has just one. A device
# with several (an iPhone Duo) has one lit; the rest are black.
choose_display() {
    local ids
    ids="$(xcrun simctl io "$UDID" enumerate \
        | awk '/Screen ID:/ {id=$3} /Screen Type: Integrated/ {print id}')"
    if [[ "$(wc -l <<<"$ids" | tr -d ' ')" -le 1 ]]; then
        return
    fi
    local id
    for id in $ids; do
        xcrun simctl io "$UDID" screenshot --type=png --display="$id" \
            "$TEMP_DIR/display-$id.png" >/dev/null 2>&1
        if ! is_black "$TEMP_DIR/display-$id.png"; then
            echo "$id"
            return
        fi
    done
    echo "error: every display of $DEVICE_NAME is black. Pick one with --display." >&2
    return 1
}

ORIGINAL_APPEARANCE="$(xcrun simctl ui "$UDID" appearance)"

cleanup() {
    rm -rf "$TEMP_DIR"
    xcrun simctl status_bar "$UDID" clear
    xcrun simctl ui "$UDID" appearance "$ORIGINAL_APPEARANCE"
}
trap cleanup EXIT

if [[ -z "$DISPLAY_ID" ]]; then
    DISPLAY_ID="$(choose_display)"
fi
echo "Using $DEVICE_NAME ($UDID)${DISPLAY_ID:+, display $DISPLAY_ID}"

xcrun simctl status_bar "$UDID" override \
    --time "9:41" \
    --batteryState charged \
    --batteryLevel 100 \
    --cellularMode active \
    --cellularBars 4 \
    --wifiBars 3

capture() {
    local path="$1"
    xcrun simctl io "$UDID" screenshot --type=png \
        ${DISPLAY_ID:+--display="$DISPLAY_ID"} "$path" >/dev/null
    echo "Saved $path"
}

if [[ "$CURRENT_ONLY" == true ]]; then
    capture "$OUTPUT_DIR/huck-$TIMESTAMP.png"
else
    for appearance in light dark; do
        xcrun simctl ui "$UDID" appearance "$appearance"
        sleep 1 # let the appearance transition finish before capturing
        capture "$OUTPUT_DIR/huck-$appearance-$TIMESTAMP.png"
    done
fi
