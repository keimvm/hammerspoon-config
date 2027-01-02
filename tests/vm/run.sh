#!/bin/sh
# scripts/vm-check から VM の中で呼ばれる。標準入力は Hammerspoon の zip。
set -eu
dir=$(mktemp -d)
pids=
trap 'kill $pids 2>/dev/null || true; rm -rf "$dir"' EXIT
trap 'exit 1' HUP INT TERM
cat >"$dir/hammerspoon.zip"
ditto -xk "$dir/hammerspoon.zip" "$dir"
swiftc tests/vm/Editor.swift -o "$dir/Editor" 2>"$dir/build.log" || { cat "$dir/build.log" >&2; exit 1; }
export PROBE_ROOT="$PWD" PROBE_DIR="$dir"
for kind in native web; do
  "$dir/Editor" "$kind" >"$dir/$kind.log" 2>&1 &
  pids="$pids $!"
done
"$dir/Hammerspoon.app/Contents/MacOS/Hammerspoon" -MJConfigFile "$PWD/tests/vm/probe.lua" \
  -SUEnableAutomaticChecks NO -SUHasLaunchedBefore YES -MJShowConsoleOnLaunch NO >"$dir/hammerspoon.log" 2>&1 &
pids="$pids $!"
i=0
while [ ! -s "$dir/done" ] && [ "$i" -lt 400 ]; do
  sleep 0.25
  i=$((i + 1))
done
cat "$dir/result" 2>/dev/null || true
if [ ! -s "$dir/done" ]; then
  echo "実機の確認が100秒以内に終わりませんでした" >&2
  tail -20 "$dir/hammerspoon.log" "$dir/native.log" "$dir/web.log" >&2
  exit 1
fi
[ "$(cat "$dir/done")" = 0 ]
