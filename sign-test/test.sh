#!/bin/bash
# Which way of signing keeps macOS permissions when an app without an Apple certificate is updated?
set -u; cd "$(dirname "$0")"; W=$(mktemp -d); sw_vers -productVersion; csrutil status
SYS="/Library/Application Support/com.apple.TCC/TCC.db"; USR="$HOME/Library/Application Support/com.apple.TCC/TCC.db"
# a certificate made on this Mac, in a keychain of its own
KC="$W/sign.keychain-db"; PW=$(uuidgen)
printf '[req]\ndistinguished_name=d\nx509_extensions=e\nprompt=no\n[d]\nCN=Local App Signing\n[e]\nbasicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\n' > "$W/c.cnf"
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$W/c.cnf" -keyout "$W/k.pem" -out "$W/c.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$W/k.pem" -in "$W/c.pem" -out "$W/i.p12" -passout pass:x; echo "p12 $?"
security create-keychain -p "$PW" "$KC"; security set-keychain-settings "$KC"; security unlock-keychain -p "$PW" "$KC"
security import "$W/i.p12" -k "$KC" -P x -T /usr/bin/codesign; security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PW" "$KC" >/dev/null; echo "partition $?"
SHA=$(/usr/bin/openssl x509 -in "$W/c.pem" -noout -fingerprint -sha1 | sed 's/.*=//;s/://g'); security list-keychains
make() { # dir build id
  mkdir -p "$1/P.app/Contents/MacOS" "$1/P.app/Contents/Frameworks/N.app/Contents/MacOS"
  for a in "$1/P.app:$3" "$1/P.app/Contents/Frameworks/N.app:$3.helper"; do p=${a%%:*}; i=${a##*:}
    clang -fobjc-arc -DBUILD="\"$2\"" probe.m -framework Foundation -framework ApplicationServices -framework AVFoundation -framework Security -o "$p/Contents/MacOS/P" || exit 1
    plutil -create xml1 "$p/Contents/Info.plist"; for kv in CFBundleIdentifier=$i CFBundleExecutable=P CFBundlePackageType=APPL CFBundleShortVersionString=$2 NSMicrophoneUsageDescription=x; do plutil -insert ${kv%%=*} -string "${kv#*=}" "$p/Contents/Info.plist"; done
  done; }
sign() { # way app id
  case $1 in
    adhoc) codesign --force --deep --sign - "$2" ;;
    dr) codesign --force --deep --sign - "$2" && codesign --force --sign - --requirements "=designated => identifier \"$3\"" "$2" ;;
    cert) codesign --force --deep --keychain "$KC" --sign $SHA "$2" ;;
  esac; echo "  sign $?"; codesign --verify --deep --strict "$2"; echo "  verify $?"; codesign -d -r- "$2" 2>&1 | grep designated; }
for way in adhoc dr cert; do id=com.example.signtest.$way; echo "=== $way"
  make "$W/$way/1" 1 $id; make "$W/$way/2" 2 $id; mkdir "$W/$way/app"; A="$W/$way/app/P.app"
  mv "$W/$way/1/P.app" "$A"; sign $way "$A" $id
  codesign -d -r- "$A" 2>/dev/null | sed -n 's/^.*designated => //p' > "$W/r"; csreq -r "$W/r" -b "$W/b" || echo "csreq failed"; X=$(xxd -p "$W/b" | tr -d '\n')
  for s in kTCCServiceAccessibility kTCCServiceListenEvent kTCCServiceMicrophone; do db=$SYS; [ $s = kTCCServiceMicrophone ] && db=$USR
    sudo sqlite3 "$db" "INSERT OR REPLACE INTO access(service,client,client_type,auth_value,auth_reason,auth_version,csreq,indirect_object_identifier_type,indirect_object_identifier,flags,last_modified) VALUES('$s','$id',0,2,3,1,X'$X',0,'UNUSED',0,strftime('%s','now'));" || echo "db failed"; done
  sudo killall tccd 2>/dev/null; sleep 2
  open -W -n "$A" --args "$W/o1" "sigtest-$way" add; echo "  v1: $(cat "$W/o1")"
  [ $way = cert ] && { security lock-keychain "$KC"; security unlock-keychain -p "$PW" "$KC"; }
  mv "$A/Contents" "$W/$way/old"; mv "$W/$way/2/P.app/Contents" "$A/Contents"; sign $way "$A" $id
  open -W -n "$A" --args "$W/o2" "sigtest-$way" read; echo "  v2: $(cat "$W/o2")"
done
