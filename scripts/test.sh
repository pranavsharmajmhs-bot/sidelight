#!/bin/zsh
# Runs the test suite. Works with full Xcode and with the Command Line Tools alone.
# Usage: scripts/test.sh [extra arguments for `swift test`, such as --filter InterruptionTests]
set -euo pipefail
cd "${0:A:h}/.."
flags=(--disable-index-store)
# Limit parallel compilers on Macs with little memory.
if (( $(sysctl -n hw.memsize) <= 8589934592 )); then flags+=(-j 2); fi
dev="$(xcode-select -p)"
if [[ "$dev" == */CommandLineTools ]]; then
  # The Command Line Tools ship Swift Testing outside the default search paths.
  fw="$dev/Library/Developer/Frameworks"; lib="$dev/Library/Developer/usr/lib"
  flags+=(-Xswiftc -F -Xswiftc "$fw" -Xlinker -F -Xlinker "$fw" -Xlinker -rpath -Xlinker "$fw" -Xlinker -rpath -Xlinker "$lib")
fi
exec swift test "${flags[@]}" "$@"
