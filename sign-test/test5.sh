#!/bin/bash
# Why does an Electron app stay open after SIGTERM when before-quit is delayed once? Released app + a tiny app with the same pattern.
set -u; W=$(mktemp -d); arch=$([ "$(uname -m)" = arm64 ] && echo mac-arm64 || echo mac-x64)
gone() { for i in $(seq 1 32); do kill -0 "$1" 2>/dev/null || { echo "closed after $((i*250)) ms"; return; }; sleep 0.25; done; echo "still open after 8 s"; }
curl -fsSL https://raw.githubusercontent.com/Azizbek-dsgn/Meyor-Releases/main/catalog.json -o "$W/cat.json"
url=$(python3 -c "import json;print(json.load(open('$W/cat.json'))['products']['montaj-hub']['assets']['$arch']['url'])"); curl -fsSL "$url" -o "$W/p.zip"; ditto -x -k "$W/p.zip" "$W/a"; A="$W/a/Crewly.app"; codesign --force --deep --sign - "$A"
"$A/Contents/MacOS/Crewly" --enable-logging=stderr > "$W/log" 2>&1 & pid=$!; sleep 8; kill -TERM $pid; echo "TERM: $(gone $pid)"; tail -15 "$W/log" | cut -c1-300; kill -9 $pid 2>/dev/null; sleep 1
open -n "$A"; sleep 6; pid=$(pgrep -f "$A/Contents/MacOS/Crewly" | head -1); (osascript -e "tell application \"$A\" to quit" 2>&1 &) ; echo "apple event: $(gone $pid)"; kill -9 $pid 2>/dev/null
mkdir "$W/m"; cd "$W/m"; npm init -y >/dev/null; npm i electron@44.11.6 >/dev/null 2>&1; node node_modules/electron/install.js 2>&1 | tail -1
for way in app.quit setImmediate exit; do cat > main.js <<M
const { app, BrowserWindow } = require('electron'); let first = true;
app.on('before-quit', e => { console.log('before-quit', first); if (first) { first = false; e.preventDefault(); const w='$way'; Promise.resolve().finally(() => { console.log('again'); w==='exit' ? app.exit(0) : w==='setImmediate' ? setTimeout(() => app.quit(), 50) : app.quit(); }); } });
app.on('will-quit', () => console.log('will-quit')); app.on('window-all-closed', () => console.log('wac'));
app.whenReady().then(() => { new BrowserWindow({ width: 300, height: 200 }); console.log('ready'); });
M
npx electron main.js > "$W/$way" 2>&1 & sleep 5; pid=$(pgrep -f 'Electron.app/Contents/MacOS/Electron main.js' | head -1); kill -TERM $pid; echo "$way: $(gone $pid) — $(tr '\n' ';' < "$W/$way" | cut -c1-200)"; kill -9 $pid 2>/dev/null; done
