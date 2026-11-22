#!/bin/sh
# install-bt-hid-watchdog — install or remove the watchdog LaunchDaemon.
# Requires root: sudo ./install-bt-hid-watchdog.sh [--uninstall]
set -e
DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$DIR/bt-hid-watchdog.sh"
PLIST="$DIR/com.tiriba.bt-hid-watchdog.plist"
DEST=/usr/local/bin/bt-hid-watchdog
DAEMON=/Library/LaunchDaemons/com.tiriba.bt-hid-watchdog.plist
LABEL=com.tiriba.bt-hid-watchdog

[ "$(id -u)" -eq 0 ] || { echo "run as root (sudo)" >&2; exit 1; }

if [ "$1" = "--uninstall" ]; then
    launchctl bootout "system/$LABEL" 2>/dev/null || true
    rm -f "$DAEMON" "$DEST"
    echo "removed $DAEMON and $DEST"
    exit 0
fi

install -o root -g wheel -m 755 "$SCRIPT" "$DEST"
install -o root -g wheel -m 644 "$PLIST" "$DAEMON"
: >> /var/log/bt-hid-watchdog.log
chown root:wheel /var/log/bt-hid-watchdog.log
chmod 644 /var/log/bt-hid-watchdog.log

launchctl bootout "system/$LABEL" 2>/dev/null || true
launchctl bootstrap system "$DAEMON"
launchctl enable "system/$LABEL"
launchctl kickstart -k "system/$LABEL"

echo "installed: $DEST"
echo "daemon:    $DAEMON"
echo "log:       /var/log/bt-hid-watchdog.log"
echo "status:    launchctl print system/$LABEL"
