#!/bin/bash
# Crewly / Downloader signed whole + own requirement, as Hustler does: start, quit on SIGTERM, what holds it back?
set -u; W=$(mktemp -d); arch=$([ "$(uname -m)" = arm64 ] && echo mac-arm64 || echo mac-x64)
curl -fsSL https://raw.githubusercontent.com/Azizbek-dsgn/Meyor-Releases/main/catalog.json -o "$W/cat.json"
one() { id=$1; url=$(python3 -c "import json;print(json.load(open('$W/cat.json'))['products']['$id']['assets']['$arch']['url'])"); bid=$(python3 -c "import json;print(json.load(open('$W/cat.json'))['products']['$id']['mac']['bundleId'])")
  D="$W/$id"; mkdir "$D"; curl -fsSL "$url" -o "$D/p.zip"; ditto -x -k "$D/p.zip" "$D/a"
  A=$(ls -d "$D"/a/*.app); exe=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$A/Contents/Info.plist")
  codesign --force --deep --sign - "$A"; codesign --force --sign - --preserve-metadata=entitlements,flags --requirements "=designated => identifier \"$bid\"" "$A"; codesign --verify --deep --strict "$A"; echo "=== $id verify $?"; codesign -d -r- "$A" 2>&1 | grep designated
  for round in 1 2; do open -n "$A"; sleep 8; pid=$(pgrep -f "$A/Contents/MacOS/$exe" | head -1); echo "round $round pid ${pid:-none}"; [ -n "$pid" ] || continue
    for n in 1 2 3; do kill -TERM "$pid" 2>/dev/null; for i in $(seq 1 24); do kill -0 "$pid" 2>/dev/null || break; sleep 0.25; done; kill -0 "$pid" 2>/dev/null || { echo "closed at signal $n after $((i*250)) ms"; break; }
      echo "signal $n: still open"; [ $n = 1 ] && [ $round = 1 ] && { sample "$pid" 1 -file "$D/s" >/dev/null 2>&1; sed -n '/Call graph/,/Thread_.*/p' "$D/s" | head -5; grep -m1 -A45 'com.apple.main-thread' "$D/s" | cut -c1-170; }; done; done
  security find-generic-password -s "$(basename "$A" .app) Safe Storage" 2>&1 | grep -c svce; }
for id in montaj-hub yukla; do one $id > "$W/$id.log" 2>&1 & done; wait; cat "$W"/*.log
