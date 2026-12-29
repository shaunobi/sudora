#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
work=$(mktemp -d)
keys=(${(f)"$(swift -e 'import CryptoKit; import Foundation
let key = Curve25519.Signing.PrivateKey()
print(key.rawRepresentation.base64EncodedString())
print(key.publicKey.rawRepresentation.base64EncodedString())')"})
export SUDORA_FEED=http://localhost:8765/appcast.xml SUDORA_UPDATE_KEY=$keys[2] SUDORA_HOME=$work/home
version() { plutil -extract CFBundleVersion raw $1/Contents/Info.plist }
scripts/installer.sh
hdiutil attach -quiet -readonly -nobrowse -mountpoint $work/disk .build/Sudora.dmg
ditto $work/disk/Sudora.app $work/Sudora.app
hdiutil detach -quiet $work/disk
old=$(version $work/Sudora.app)
scripts/installer.sh
new=$(version .build/installer/Sudora.app)
[[ $old != $new ]]
print -r -- $keys[1] | scripts/appcast.sh http://localhost:8765/
python3 -m http.server 8765 --bind 127.0.0.1 --directory .build/appcast > $work/requests 2>&1 &
server=$!
trap 'kill $server 2>/dev/null; cat $work/requests' EXIT
$work/Sudora.app/Contents/MacOS/Sudora &
sudora=$!
for i in {1..45}; do sleep 1; if grep -q "GET /Sudora.dmg" $work/requests; then break; fi; done
sleep 15
kill -0 $sudora
test -f $SUDORA_HOME/mail.sqlite
kill $sudora
for i in {1..30}; do sleep 1; if [[ $(version $work/Sudora.app) == $new ]]; then break; fi; done
[[ $(version $work/Sudora.app) == $new ]]
codesign --verify --deep --strict $work/Sudora.app
test -f $SUDORA_HOME/mail.sqlite
echo "Updated itself from $old to $new"
