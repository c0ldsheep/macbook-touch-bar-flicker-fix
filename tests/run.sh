#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
flags=(-Wall -Wextra -Werror -O2 -fobjc-arc -framework AppKit -framework Foundation -framework IOKit)
for arch in arm64 x86_64; do
  clang -arch "$arch" "${flags[@]}" tbkeep.m -o "$tmp/tbkeep-$arch"
done
bin="$tmp/tbkeep-$(uname -m)"
"$bin" version
"$bin" help | grep -q 'dim on|fade|hold|off'
clang "${flags[@]}" tests/behavior.m -o "$tmp/test"
TBKEEP_DIR="$tmp/mock-settings" "$tmp/test"
for signal in 1 2 15 13; do
  log="$tmp/trial-$signal"
  TBKEEP_DIR="$tmp/mock-settings" "$tmp/test" trial < <(sleep 5) >"$log" &
  pid=$!
  for _ in {1..60}; do
    if grep -q 'Does it flicker' "$log"; then break; fi
    sleep 0.05
  done
  grep -q 'Does it flicker' "$log"
  kill -"$signal" "$pid"
  rc=0
  wait "$pid" || rc=$?
  test "$rc" = "$((128 + signal))"
  grep -q 'Previous settings restored' "$log"
done
echo "PASS interrupted trials restore level, mode and brightness on HUP, INT, TERM and PIPE"
bash -n install.sh
bash -n uninstall.sh
bash tests/installer.sh
