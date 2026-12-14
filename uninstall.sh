#!/bin/bash
set -euo pipefail
# Removes tbkeep and gives the Touch Bar back to macOS (auto-brightness and normal dimming).
if [ "$(id -u)" -eq 0 ]; then
  echo "Run this as your normal user, without sudo."
  exit 1
fi
LABEL="local.tbkeep"
DEST="$HOME/Library/Application Support/tbkeep"

SERVICE="gui/$(id -u)/$LABEL"
if ! launchctl bootout "$SERVICE" 2>/dev/null; then
  # launchctl print returns 113 for a missing service. Fail closed otherwise.
  status=0
  launchctl print "$SERVICE" >/dev/null 2>&1 || status=$?
  if [ "$status" -ne 113 ]; then
    echo "Could not confirm the background job stopped. Installation preserved." >&2
    exit 1
  fi
fi
if [ -x "$DEST/tbkeep" ]; then
  if ! "$DEST/tbkeep" auto; then
    echo "Could not restore Touch Bar state; keeping the binary for recovery."
    exit 1
  fi
fi
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist" "$HOME/Library/Logs/tbkeep.log"
LINK="$HOME/.local/bin/tbkeep"
if [ -L "$LINK" ] && [ "$(readlink "$LINK")" = "$DEST/tbkeep" ]; then
  rm -f "$LINK"
fi
rm -rf "$DEST"
echo "tbkeep removed. The Touch Bar is back to macOS's normal behaviour."
