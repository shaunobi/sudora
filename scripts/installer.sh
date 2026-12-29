#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
folder=.build/installer
dmg=.build/Sudora.dmg
rm -rf $folder $dmg
mkdir -p $folder
scripts/bundle.sh full $folder/Sudora.app
ln -s /Applications $folder/Applications
identity=$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')
if [[ -z $identity && ${1:-test} == release ]]; then echo "A release needs a Developer ID Application certificate." >&2; exit 1; fi
if [[ -n $identity ]]; then stamp=--timestamp; else stamp=--timestamp=none; fi
codesign --force --options runtime $stamp --sign "${identity:--}" $folder/Sudora.app
codesign --verify --strict $folder/Sudora.app
hdiutil create -quiet -volname Sudora -srcfolder $folder -format UDZO $dmg
if [[ ${1:-test} == release ]]; then
    codesign --timestamp --sign $identity $dmg
    xcrun notarytool submit $dmg --key $NOTARY_KEY --key-id $NOTARY_KEY_ID --issuer $NOTARY_ISSUER --wait
    xcrun stapler staple $dmg
    spctl --assess --type open --context context:primary-signature $dmg
fi
echo "Built $PWD/$dmg (${1:-test})"
