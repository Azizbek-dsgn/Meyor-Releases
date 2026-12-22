#!/bin/bash
# Real packages: only the outer bundle is signed again (own requirement). Which files change, does the app start, does it quit on SIGTERM?
set -u; W=$(mktemp -d); arch=$([ "$(uname -m)" = arm64 ] && echo mac-arm64 || echo mac-x64)
curl -fsSL https://raw.githubusercontent.com/Azizbek-dsgn/Meyor-Releases/main/catalog.json -o "$W/cat.json"
sums() { (cd "$1" && find . -type f -print0 | sort -z | xargs -0 shasum); }
one() { id=$1; url=$(python3 -c "import json;print(json.load(open('$W/cat.json'))['products']['$id']['assets']['$arch']['url'])"); bid=$(python3 -c "import json;print(json.load(open('$W/cat.json'))['products']['$id']['mac']['bundleId'])")
  D="$W/$id"; mkdir "$D"; curl -fsSL "$url" -o "$D/p.${url##*.}"
  case $url in *.zip) ditto -x -k "$D/p.zip" "$D/a";; *) mkdir "$D/m"; hdiutil attach -quiet -nobrowse -readonly -mountpoint "$D/m" "$D/p.dmg"; ditto "$D"/m/*.app "$D/a/$(basename "$D"/m/*.app)";; esac
  A=$(ls -d "$D"/a/*.app); exe=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$A/Contents/Info.plist")
  echo "=== $id"; codesign --verify --deep --strict "$A"; echo "released: verify $?"; codesign -d --entitlements - "$A" 2>&1 | head -4; codesign -dv "$A" 2>&1 | grep flags
  sums "$A" > "$D/s0"
  codesign --force --sign - --preserve-metadata=entitlements,flags --requirements "=designated => identifier \"$bid\"" "$A"; echo "sign $?"; codesign --verify --deep --strict "$A"; echo "verify $?"; codesign -d -r- "$A" 2>&1 | grep designated
  sums "$A" > "$D/s2"; echo "changed: $(diff "$D/s0" "$D/s2" | grep '^>')"
  open -n "$A"; sleep 10; pid=$(pgrep -f "$A/Contents/MacOS/$exe" | head -1); echo "running pid: ${pid:-none}"
  if [ -n "$pid" ]; then kill -TERM "$pid"; for i in $(seq 1 60); do kill -0 "$pid" 2>/dev/null || break; sleep 0.25; done; kill -0 "$pid" 2>/dev/null && echo "still open after 15 s" || echo "closed after $((i*250)) ms"; sleep 1; pgrep -fl "$A" | head -5; fi; }
for id in uzdictate montaj-hub yukla; do one $id > "$W/$id.log" 2>&1 & done; wait; cat "$W"/*.log
