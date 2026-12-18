#!/bin/bash
# Installs tbkeep, the MacBook Pro Touch Bar flicker fix.
# Builds tbkeep from source on this Mac and starts it at every login. No admin password needed.
# Running it again updates an existing install and keeps your level.
set -euo pipefail
umask 077
unset TBKEEP_DIR
if [ "$(id -u)" -eq 0 ]; then
  echo "Run this as your normal user, without sudo." >&2
  exit 1
fi
cd "$(dirname "$0")"

LABEL="local.tbkeep"
DEST="$HOME/Library/Application Support/tbkeep"
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"
LINK_DIR="$HOME/.local/bin"

echo "Installing the Touch Bar flicker fix (tbkeep)..."

if [ "$(uname -s)" != "Darwin" ]; then
  echo "This only works on a Mac."
  exit 1
fi

if ! xcode-select -p >/dev/null 2>&1 || ! xcrun --find clang >/dev/null 2>&1; then
  echo
  echo "Apple's free Command Line Tools are needed to build tbkeep."
  echo "A window will open: click Install and wait until it finishes. Then run ./install.sh again."
  xcode-select --install >/dev/null 2>&1 || true
  exit 1
fi

# Build into a new file and check this Mac before installing anything.
for path in "$DEST/tbkeep" "$DEST/uninstall.sh" "$DEST/level" "$AGENT"; do
  if [ -L "$DEST" ] || [ -L "$path" ] || { [ -e "$path" ] && [ ! -f "$path" ]; }; then
    echo "Unexpected file or symlink in the installation. No changes made." >&2
    exit 1
  fi
done
mkdir -p "$DEST" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
stage=$(mktemp -d "$DEST/.stage.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
clang -fobjc-arc -O2 -framework Foundation -framework AppKit -framework IOKit tbkeep.m -o "$stage/tbkeep"
if ! "$stage/tbkeep" check; then
  rm -f "$stage/tbkeep"
  echo "Nothing was installed."
  exit 1
fi
cp uninstall.sh "$stage/uninstall.sh"
chmod +x "$stage/uninstall.sh"

# Start at every login. KeepAlive restarts tbkeep if it crashes, but not after it stops on purpose.
cat > "$stage/agent.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>$DEST/tbkeep</string>
		<string>run</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<dict>
		<key>SuccessfulExit</key>
		<false/>
	</dict>
	<key>LimitLoadToSessionType</key>
	<string>Aqua</string>
	<key>StandardErrorPath</key>
	<string>$HOME/Library/Logs/tbkeep.log</string>
</dict>
</plist>
EOF
plutil -lint "$stage/agent.plist" >/dev/null
domain="gui/$(id -u)"
service="$domain/$LABEL"
# Only back up files owned by this installation. Leave user settings in place.
for name in tbkeep uninstall.sh; do
  if [ -f "$DEST/$name" ]; then cp -p "$DEST/$name" "$stage/$name.old"; fi
done
if [ -f "$AGENT" ]; then cp -p "$AGENT" "$stage/agent.old"; fi
loaded=no
status=0
launchctl print "$service" >/dev/null 2>&1 || status=$?
case "$status" in
  0) launchctl bootout "$service"; loaded=yes ;;
  113) ;;
  *) echo "Cannot check the existing job. Installation left unchanged." >&2; exit 1 ;;
esac

replacement_loaded=no
restore_installation() {
  trap - EXIT
  echo "Update failed. Restoring the previous installation." >&2
  if [ "$replacement_loaded" = yes ]; then
    launchctl bootout "$service" || echo "Could not unload the replacement job." >&2
  fi
  for name in tbkeep uninstall.sh; do
    if [ -f "$stage/$name.old" ]; then mv -f "$stage/$name.old" "$DEST/$name"
    else rm -f "$DEST/$name"; fi
  done
  if [ -f "$stage/agent.old" ]; then mv -f "$stage/agent.old" "$AGENT"
  else rm -f "$AGENT"; fi
  if [ "$loaded" = yes ] && [ -f "$AGENT" ]; then
    launchctl bootstrap "$domain" "$AGENT" || { sleep 2; launchctl bootstrap "$domain" "$AGENT"; } || echo "Restart the previous job by logging in again." >&2
  fi
  rm -rf "$stage"
  exit 1
}
trap restore_installation EXIT
mv -f "$stage/tbkeep" "$DEST/tbkeep"
mv -f "$stage/uninstall.sh" "$DEST/uninstall.sh"
mv -f "$stage/agent.plist" "$AGENT"
if ! launchctl bootstrap "$domain" "$AGENT" 2>/dev/null; then
  sleep 2
  launchctl bootstrap "$domain" "$AGENT"
fi
replacement_loaded=yes

# Bootstrap can succeed even when the new process exits during startup.
# Require the same running PID on two samples before discarding the backup.
running_pid() {
  launchctl print "$service" | awk '
    $1 == "state" && $2 == "=" && $3 == "running" { running = 1 }
    $1 == "pid" && $2 == "=" && $3 ~ /^[1-9][0-9]*$/ { pid = $3 }
    END { if (running && pid) print pid }'
}
previous=""
ready=no
for attempt in {1..6}; do
  pid=$(running_pid) || pid=""
  if [ -n "$pid" ] && [ "$pid" = "$previous" ]; then
    ready=yes
    break
  fi
  previous=$pid
  sleep 1
done
if [ "$ready" != yes ]; then
  echo "The new background job did not stay running." >&2
  exit 1
fi
trap 'rm -rf "$stage"' EXIT

# The tbkeep command.
mkdir -p "$LINK_DIR"
LINK="$LINK_DIR/tbkeep"
if [ -L "$LINK" ] && [ "$(readlink "$LINK")" = "$DEST/tbkeep" ]; then
  : # Already linked to this installation.
elif [ -e "$LINK" ] || [ -L "$LINK" ]; then
  echo "Note: $LINK already exists. Use $DEST/tbkeep for this installation."
else
  ln -s "$DEST/tbkeep" "$LINK"
fi

echo
"$DEST/tbkeep" status
echo
echo "Check the background job and brightness above. On Intel/T2, idle changes are opt-in."
if [ "$(readlink "$LINK" || true)" != "$DEST/tbkeep" ]; then
  echo "Use the full path to avoid running a different program: \"$DEST/tbkeep\" help"
  exit 0
fi
case ":$PATH:" in
  *":$LINK_DIR:"*)
    echo "Change the level any time with: tbkeep 70   (all commands: tbkeep help)" ;;
  *)
    echo "Change the level any time with: \"$DEST/tbkeep\" 70"
    echo "To type just 'tbkeep', run this once and open a new Terminal window:"
    echo "  echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ~/.zshrc" ;;
esac
