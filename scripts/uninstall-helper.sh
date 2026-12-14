#!/bin/sh
# Removes Ventra's root helper. Stopping it puts every fan back to auto.
# Usage: sudo scripts/uninstall-helper.sh
set -u
LABEL=dev.andreas.ventra.helper
if [ "$(id -u)" -ne 0 ]; then
  echo "run with sudo: sudo $0" >&2
  exit 1
fi
launchctl bootout "system/$LABEL" 2>/dev/null || true
rm -f "/Library/PrivilegedHelperTools/$LABEL" "/Library/LaunchDaemons/$LABEL.plist"
echo "Ventra helper removed."
