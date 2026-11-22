#!/bin/sh
# bt-hid-watchdog — restart bluetoothd when a bonded LE HID link is up but
# its IOHIDUserDevice node never appears (MT7902, macOS 26).
#
# The controller and the GATT link come back after a reconnect, but
# bluetoothd skips the HID Report Map read and only creates a keyboard node.
# A bluetoothd restart clears that cache and restores the mouse node.
#
# Usage:
#   bt-hid-watchdog.sh [--once] [--dry-run]
#
# Environment overrides:
#   BT_WATCHDOG_DEVICE    HID product name (default: X6 Mouse1)
#   BT_WATCHDOG_ADDR      LE address, colon form (default: B6:6B:17:ED:FE:BA)
#   BT_WATCHDOG_HID_ADDR  address shown by IOHIDUserDevice (default: ADDR)
#   BT_WATCHDOG_INTERVAL  seconds between checks (default: 2)
#   BT_WATCHDOG_FAILS     consecutive misses before restart (default: 3)
#   BT_WATCHDOG_GRACE     seconds the link must stay up first (default: 10)
#   BT_WATCHDOG_LIVENESS  seconds to wait for ATT traffic after reconnect (default: 30)
#   BT_WATCHDOG_LINK_POLL seconds between link polls when the node exists (default: 15)
#   BT_WATCHDOG_COOLDOWN  seconds between restarts (default: 90)
#   BT_WATCHDOG_MAX       max restarts per hour (default: 5)
#   BT_WATCHDOG_LOG       log path (default: /var/log/bt-hid-watchdog.log)

DEVICE=${BT_WATCHDOG_DEVICE:-X6 Mouse1}
ADDR=${BT_WATCHDOG_ADDR:-}
HID_ADDR=${BT_WATCHDOG_HID_ADDR:-}
INTERVAL=${BT_WATCHDOG_INTERVAL:-2}
FAILS=${BT_WATCHDOG_FAILS:-3}
GRACE=${BT_WATCHDOG_GRACE:-10}
LIVENESS=${BT_WATCHDOG_LIVENESS:-30}
LINK_POLL=${BT_WATCHDOG_LINK_POLL:-15}
COOLDOWN=${BT_WATCHDOG_COOLDOWN:-90}
MAX=${BT_WATCHDOG_MAX:-5}
LOG=${BT_WATCHDOG_LOG:-/var/log/bt-hid-watchdog.log}

DRY_RUN=0
ONCE=0
for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY_RUN=1 ;;
        --once) ONCE=1 ;;
        *) echo "unknown option: $arg" >&2; exit 2 ;;
    esac
done

addr_dash=""
hid_addr_dash=""

set_addr() {
    [ -n "$1" ] || return 1
    ADDR=$(printf '%s' "$1" | tr '-' ':')
    addr_dash=$(printf '%s' "$ADDR" | tr 'A-F' 'a-f' | tr ':' '-')
    if [ -z "$HID_ADDR" ]; then
        hid_addr_dash=$addr_dash
    fi
    return 0
}

resolve_addr() {
    if [ "$IS_ROOT" -eq 0 ] && command -v blueutil >/dev/null 2>&1; then
        blueutil --paired 2>/dev/null | awk -v name="$DEVICE" '
            index($0, name) && /address:/ { gsub(/,/, "", $2); print $2; exit }
        '
    else
        system_profiler SPBluetoothDataType 2>/dev/null | awk -v name="$DEVICE" '
            index($0, name":") { found = 1; next }
            found && /Address:/ { print $2; exit }
        '
    fi
}

log() {
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG" 2>/dev/null || true
}

rotate() {
    [ -f "$LOG" ] || return 0
    size=$(wc -c < "$LOG" 2>/dev/null || echo 0)
    if [ "$size" -gt 1048576 ]; then
        tail -c 262144 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
    fi
}

IS_ROOT=0
[ "$(id -u)" -eq 0 ] && IS_ROOT=1

BLUEUTIL_OK=0
if [ "$IS_ROOT" -eq 0 ] && command -v blueutil >/dev/null 2>&1; then
    power=$(blueutil --power 2>/dev/null) || power=""
    case "$power" in
        0|1) BLUEUTIL_OK=1 ;;
    esac
fi

profiler_link_up() {
    system_profiler SPBluetoothDataType -detailLevel mini 2>/dev/null | awk -v name="$DEVICE" '
        /^[[:space:]]*Connected:/ { inconn = 1; next }
        /^[[:space:]]*Not Connected:/ { inconn = 0 }
        inconn && index($0, name) { found = 1 }
        END { exit found ? 0 : 1 }
    '
}

link_up() {
    if [ "$BLUEUTIL_OK" -eq 1 ]; then
        blueutil --connected 2>/dev/null | grep -qi "address: $addr_dash, connected"
        return $?
    fi
    profiler_link_up
}

hid_present() {
    ioreg -c IOHIDUserDevice -r -l -w0 2>/dev/null | grep -qF "\"DeviceAddress\" = \"$hid_addr_dash\""
}

ntfy_count() {
    ioreg -l -w0 2>/dev/null | sed -n 's/.*MtkBtPatch" = "\([^"]*\)".*/\1/p' \
        | sed -n 's/.*ntfy=\([0-9][0-9]*\).*/\1/p' | head -1
}

try_restart() {
    reason=$1
    rnow=$(date +%s)
    if [ $((rnow - last_restart)) -lt "$COOLDOWN" ]; then
        return 1
    fi
    if [ "$restarts" -ge "$MAX" ]; then
        log "restart limit reached ($MAX/h), waiting"
        return 1
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        log "DRY-RUN: $reason; would restart bluetoothd"
        return 1
    fi
    log "$reason; restarting bluetoothd"
    launchctl kickstart -k system/com.apple.bluetoothd >> "$LOG" 2>&1 || log "kickstart failed rc=$?"
    last_restart=$rnow
    restarts=$((restarts + 1))
    rotate
    sleep 10
    return 0
}

if [ -n "$ADDR" ]; then
    set_addr "$ADDR"
else
    set_addr "$(resolve_addr)"
fi
if [ -n "$HID_ADDR" ]; then
    hid_addr_dash=$(printf '%s' "$HID_ADDR" | tr 'A-F' 'a-f' | tr ':' '-')
fi

misses=0
restarts=0
last_restart=0
hour_start=$(date +%s)
link_state=""
link_since=0
probe_until=0
ntfy_base=""
next_link_check=0
next_addr_resolve=0

log "watching device=\"$DEVICE\" addr=${ADDR:-unresolved} hid_addr=${HID_ADDR:-auto} interval=${INTERVAL}s fails=$FAILS grace=${GRACE}s liveness=${LIVENESS}s cooldown=${COOLDOWN}s max=$MAX/h root=$IS_ROOT"

while :; do
    now=$(date +%s)

    if [ "$now" -ge "$next_addr_resolve" ]; then
        if [ -z "$addr_dash" ] || { [ "$link_state" = "down" ] && ! hid_present; }; then
            new_addr=$(resolve_addr)
            if [ -n "$new_addr" ] && [ "$new_addr" != "$ADDR" ]; then
                set_addr "$new_addr"
                log "resolved address $ADDR"
            fi
            next_addr_resolve=$((now + 60))
        fi
    fi

    if hid_present; then
        # A node can survive a disconnect and stop delivering reports, so the
        # link is polled less often and ATT traffic is checked after reconnect.
        if [ "$now" -ge "$next_link_check" ]; then
            if link_up; then
                if [ "$link_state" != "up" ]; then
                    log "link up with HID node"
                    link_state="up"
                    link_since=$now
                    probe_until=$((now + LIVENESS))
                    ntfy_base=$(ntfy_count)
                fi
            else
                if [ "$link_state" != "down" ]; then
                    log "link down (HID node still present)"
                    link_state="down"
                fi
                link_since=0
                probe_until=0
            fi
            next_link_check=$((now + LINK_POLL))
        fi

        if [ "$link_state" = "up" ] && [ "$probe_until" -gt 0 ]; then
            cur=$(ntfy_count)
            if [ -n "$cur" ] && [ "$cur" != "$ntfy_base" ]; then
                log "ATT traffic after reconnect (ntfy $ntfy_base -> $cur)"
                probe_until=0
            elif [ "$now" -ge "$probe_until" ]; then
                if link_up; then
                    try_restart "no ATT traffic after reconnect (ntfy=$ntfy_base)"
                else
                    log "link down before liveness restart"
                    link_state="down"
                    link_since=0
                fi
                probe_until=0
            fi
        fi

        [ "$misses" -gt 0 ] && log "HID node back after $misses miss(es)"
        misses=0
        nap=$INTERVAL
    else
        if link_up; then
            if [ "$link_state" != "up" ]; then
                log "link up without HID node"
                link_state="up"
                link_since=$now
                probe_until=0
            fi
            misses=$((misses + 1))
            if [ "$misses" -ge "$FAILS" ] && [ $((now - link_since)) -ge "$GRACE" ]; then
                try_restart "link up, no HID node for $misses checks"
                misses=0
            fi
        else
            if [ "$link_state" != "down" ]; then
                log "link down"
                link_state="down"
            fi
            misses=0
            link_since=0
            probe_until=0
        fi
        next_link_check=0
        nap=$((INTERVAL * 2))
    fi

    now=$(date +%s)
    if [ $((now - hour_start)) -ge 3600 ]; then
        hour_start=$now
        restarts=0
    fi

    if [ "$ONCE" -eq 1 ]; then
        if link_up; then echo "link=up"; else echo "link=down"; fi
        if hid_present; then echo "hid=present"; else echo "hid=missing"; fi
        exit 0
    fi

    sleep "$nap"
done
