#!/bin/zsh
# Unit tests for the pure modules (wm/strip.lua, wm/layout.lua). No Hammerspoon
# needed -- these files deliberately contain no hs.* calls.
cd "$(dirname "$0")/.."
fail=0
for t in tests/test_*.lua; do
   echo "=== $t"
   lua "$t" || fail=1
done
exit $fail
