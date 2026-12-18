#!/bin/bash
set -euo pipefail
unset TBKEEP_DIR
# Removes tbkeep and gives the Touch Bar back to macOS (auto-brightness and normal dimming).
if [ "$(id -u)" -eq 0 ]; then
  echo "Run this as your normal user, without sudo."
  exit 1
fi
LABEL="local.tbkeep"
DEST="$HOME/Library/Application Support/tbkeep"

if [ -L "$DEST" ] || [ -L "$DEST/tbkeep" ]; then
  echo "Unexpected symlink. Installation preserved." >&2
  exit 1
fi
SERVICE="gui/$(id -u)/$LABEL"
stopped=no
if launchctl bootout "$SERVICE" 2>/dev/null; then
  stopped=yes
else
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
    echo "Could not restore Touch Bar state. Keeping the installation for recovery." >&2
    if [ "$stopped" = yes ]; then
      agent="$HOME/Library/LaunchAgents/$LABEL.plist"
      domain="gui/$(id -u)"
      if ! launchctl bootstrap "$domain" "$agent"; then
        sleep 2
        launchctl bootstrap "$domain" "$agent" || true
      fi
      sleep 1
      if ! launchctl print "$SERVICE" 2>/dev/null | grep -E '^[[:space:]]*state = running$' >/dev/null; then
        echo "Could not confirm tbkeep restarted. Log in again to restart it." >&2
      fi
    fi
    exit 1
  fi
fi
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist" "$HOME/Library/Logs/tbkeep.log"
LINK="$HOME/.local/bin/tbkeep"
if [ -L "$LINK" ] && [ "$(readlink "$LINK")" = "$DEST/tbkeep" ]; then
  rm -f "$LINK"
fi
for name in tbkeep level dim mode wake-pending uninstall.sh; do
  rm -f "$DEST/$name"
done
rmdir "$DEST" 2>/dev/null || echo "Left other files in $DEST."
echo "tbkeep removed. The Touch Bar is back to macOS's normal behaviour."
