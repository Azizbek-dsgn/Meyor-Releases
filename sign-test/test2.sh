#!/bin/bash
# 1) the key kept through /usr/bin/security is readable by an updated app without a question
# 2) real packages: stable signature verifies; plain ad-hoc signing afterwards gives back the released bytes (delta updates)
set -u; cd "$(dirname "$0")"; W=$(mktemp -d); sw_vers -productVersion
cat > "$W/k.m" <<'M'
#import <Foundation/Foundation.h>
int main(int c,char**v){@autoreleasepool{ NSTask*t=[NSTask new];t.launchPath=@"/usr/bin/security";NSPipe*p=[NSPipe pipe],*o=[NSPipe pipe];
 t.arguments=!strcmp(v[2],"add")?@[@"-i"]:@[@"find-generic-password",@"-s",@"sigtest-cli",@"-a",@"key",@"-w"]; t.standardInput=p;t.standardOutput=o;[t launch];
 if(!strcmp(v[2],"add"))[p.fileHandleForWriting writeData:[@"add-generic-password -U -s \"sigtest-cli\" -a \"key\" -w \"c2VjcmV0\"\n" dataUsingEncoding:4]];[p.fileHandleForWriting closeFile];
 NSData*d=[o.fileHandleForReading readDataToEndOfFile];[t waitUntilExit];
 [[NSString stringWithFormat:@"%s build %s status %d out %@",v[2],BUILD,t.terminationStatus,[[NSString alloc]initWithData:d encoding:4]] writeToFile:@(v[1]) atomically:YES encoding:4 error:nil];}return 0;}
M
mkdir -p "$W/K.app/Contents/MacOS"; plutil -create xml1 "$W/K.app/Contents/Info.plist"; for kv in CFBundleIdentifier=com.example.k CFBundleExecutable=K CFBundlePackageType=APPL; do plutil -insert ${kv%%=*} -string "${kv#*=}" "$W/K.app/Contents/Info.plist"; done
for b in 1 2; do clang -fobjc-arc -DBUILD="\"$b\"" "$W/k.m" -framework Foundation -o "$W/K.app/Contents/MacOS/K"; codesign --force --sign - "$W/K.app" 2>/dev/null; open -W -n "$W/K.app" --args "$W/o$b" $([ $b = 1 ] && echo add || echo read); cat "$W/o$b"; echo; done
arch=$([ "$(uname -m)" = arm64 ] && echo mac-arm64 || echo mac-x64)
curl -fsSL https://raw.githubusercontent.com/Azizbek-dsgn/Meyor-Releases/main/catalog.json -o "$W/cat.json"
sums() { (cd "$1" && find . -type f -print0 | sort -z | xargs -0 shasum); }
one() { id=$1; url=$(python3 -c "import json,sys;print(json.load(open('$W/cat.json'))['products']['$id']['assets']['$arch']['url'])"); bid=$(python3 -c "import json;print(json.load(open('$W/cat.json'))['products']['$id']['mac']['bundleId'])")
  D="$W/$id"; mkdir "$D"; curl -fsSL "$url" -o "$D/p.${url##*.}"
  case $url in *.zip) ditto -x -k "$D/p.zip" "$D/a";; *) mkdir "$D/m"; hdiutil attach -quiet -nobrowse -readonly -mountpoint "$D/m" "$D/p.dmg"; ditto "$D"/m/*.app "$D/a/$(basename "$D"/m/*.app)";; esac
  A=$(ls -d "$D"/a/*.app); { echo "=== $id $url"; codesign -d -r- "$A" 2>&1 | grep designated; sums "$A" > "$D/s0"
  codesign --force --deep --sign - "$A" 2>/dev/null; sums "$A" > "$D/s1"; echo "ad-hoc again: $(diff "$D/s0" "$D/s1" | grep -c '^>') files differ"
  codesign --force --sign - --requirements "=designated => identifier \"$bid\"" "$A"; echo "sign $?"; codesign --verify --deep --strict "$A"; echo "verify $?"; codesign -d -r- "$A" 2>&1 | grep designated
  sums "$A" > "$D/s2"; echo "stable: $(diff "$D/s0" "$D/s2" | grep '^>')"
  codesign --force --deep --sign - "$A" 2>/dev/null; sums "$A" > "$D/s3"; echo "back to ad-hoc: $(diff "$D/s1" "$D/s3" | grep -c '^>') files differ from ad-hoc, $(diff "$D/s0" "$D/s3" | grep -c '^>') from released"; } > "$D/log" 2>&1; cat "$D/log"; }
for id in uzdictate montaj-hub yukla; do one $id & done; wait
