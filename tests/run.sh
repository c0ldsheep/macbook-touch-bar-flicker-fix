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
bash -n install.sh
bash -n uninstall.sh
bash tests/installer.sh
