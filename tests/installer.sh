#!/bin/bash
# Run the shell scripts in a temporary home. Simulate the compiler and launchd.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/Test Home"
export PATH="$tmp/bin:/usr/bin:/bin:/usr/sbin:/sbin"
mkdir -p "$tmp/bin" "$HOME"
cat > "$tmp/bin/clang" <<'MOCK'
#!/bin/bash
cat > "${!#}" <<'PROGRAM'
#!/bin/bash
case "$1" in
  check) exit "${CHECK_FAIL:-0}" ;;
  auto) exit "${AUTO_FAIL:-0}" ;;
  status) echo "Mock status" ;;
  *) exit 1 ;;
esac
PROGRAM
chmod +x "${!#}"
MOCK
cat > "$tmp/bin/launchctl" <<'MOCK'
#!/bin/bash
case "$1" in
  print)
    [ -f "$HOME/running" ] || exit 113
    if [ -f "$HOME/exited" ]; then echo "state = not running"
    else printf 'state = running\npid = 123\n'; fi ;;
  bootout) [ -f "$HOME/running" ] || exit 113; rm "$HOME/running" ;;
  bootstrap)
    if [ -f "$HOME/fail" ]; then
      echo x >> "$HOME/fail"
      if [ "$(wc -l < "$HOME/fail")" -le 2 ]; then exit 1; fi
    fi
    plutil -lint "$3" >/dev/null || exit 1
    rm -f "$HOME/exited"
    if [ -f "$HOME/crash-next" ]; then mv "$HOME/crash-next" "$HOME/exited"; fi
    touch "$HOME/running" ;;
  *) exit 2 ;;
esac
MOCK
for tool in sleep xcrun xcode-select; do
  printf '#!/bin/bash\nexit 0\n' > "$tmp/bin/$tool"
done
chmod +x "$tmp/bin/"*
test "$(command -v launchctl)" = "$tmp/bin/launchctl"
test "$(command -v clang)" = "$tmp/bin/clang"
dest="$HOME/Library/Application Support/tbkeep"
link="$HOME/.local/bin/tbkeep"
if CHECK_FAIL=1 bash install.sh >/dev/null; then exit 1; fi
test ! -e "$dest/tbkeep"
bash install.sh >/dev/null
test -f "$HOME/running"
test "$(readlink "$link")" = "$dest/tbkeep"
echo 0.70 > "$dest/level"
echo keep > "$dest/dim"
echo '# Previous version' >> "$dest/tbkeep"
touch "$HOME/crash-next"
if bash install.sh > "$tmp/out" 2>&1; then exit 1; fi
grep -q 'did not stay running' "$tmp/out"
grep -q 'Previous version' "$dest/tbkeep"
test -f "$HOME/running" && test ! -f "$HOME/exited"
touch "$HOME/fail"
if bash install.sh > "$tmp/out" 2>&1; then exit 1; fi
grep -q 'Previous version' "$dest/tbkeep"
test -f "$HOME/running"
rm "$link"
ln -s "$HOME/unrelated" "$link"
bash install.sh >/dev/null
test "$(cat "$dest/level")" = 0.70
test "$(cat "$dest/dim")" = keep
test "$(readlink "$link")" = "$HOME/unrelated"
touch "$dest/notes"
if AUTO_FAIL=1 bash uninstall.sh >/dev/null; then exit 1; fi
test -x "$dest/tbkeep"
test -f "$HOME/running"
touch "$HOME/crash-next"
if AUTO_FAIL=1 bash uninstall.sh >"$tmp/out" 2>&1; then exit 1; fi
grep -q 'Could not confirm tbkeep restarted' "$tmp/out"
launchctl bootout "gui/$(id -u)/local.tbkeep"
if AUTO_FAIL=1 bash uninstall.sh >/dev/null; then exit 1; fi
test ! -f "$HOME/running"
bash uninstall.sh >/dev/null
test ! -e "$dest/tbkeep"
test -f "$dest/notes"
test "$(readlink "$link")" = "$HOME/unrelated"
echo "PASS mock install, upgrade rollback, preserved settings, uninstall recovery and unrelated files"
