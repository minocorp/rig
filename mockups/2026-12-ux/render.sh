#!/usr/bin/env bash
# Renders every screen to renders/. No permissions needed; nothing appears on screen.
set -euo pipefail
cd "$(dirname "$0")"
out=renders; mkdir -p "$out"
# Screens render in parallel, each in its own process.
home=$(mktemp -d); trap 'rm -rf "$home"' EXIT
mkdir -p "$home/Library/Application Support/Rig"
cp sample-config.json "$home/Library/Application Support/Rig/config.json"
swift build -q
bin=$(swift build --show-bin-path)
pids=()
for s in onboarding modules shortcuts permissions controlcenter; do
  CFFIXED_USER_HOME=$home "$bin/Current" --screen "$s" --snapshot "$PWD/$out/current-$s.png" &
  pids+=($!)
done
for s in $("$bin/Proposed" --list); do
  "$bin/Proposed" --screen "$s" --snapshot "$PWD/$out/proposed-$s.png" &
  pids+=($!)
done
for pid in "${pids[@]}"; do wait "$pid"; done
