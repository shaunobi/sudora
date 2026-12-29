#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
kind=${1:-test}
folder=.build/installer
app=$folder/Sudora.app
dmg=.build/Sudora.dmg
feed=${SUDORA_FEED:-https://github.com/shaunobi/sudora/releases/latest/download/appcast.xml}
key=${SUDORA_UPDATE_KEY:-}
identity=$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')
if [[ $kind == release && ( -z $identity || -z $key ) ]]; then
    echo "A release needs a Developer ID Application certificate and an update key." >&2
    exit 1
fi
rm -rf $folder $dmg
mkdir -p $folder
scripts/bundle.sh full $app
info=$app/Contents/Info.plist
plutil -insert SUFeedURL -string $feed $info
plutil -insert SUPublicEDKey -string "$key" $info
plutil -insert SUEnableAutomaticChecks -bool YES $info
plutil -insert SUAutomaticallyUpdate -bool YES $info
plutil -insert SUVerifyUpdateBeforeExtraction -bool YES $info
plutil -insert SUScheduledCheckInterval -integer 3600 $info
if [[ $feed == http://localhost* ]]; then plutil -insert NSAppTransportSecurity.NSAllowsLocalNetworking -bool YES $info; fi
if [[ $kind == release ]]; then scripts/sign.sh $app $identity --options runtime --timestamp; else scripts/sign.sh $app; fi
ln -s /Applications $folder/Applications
hdiutil create -quiet -volname Sudora -srcfolder $folder -format UDZO $dmg
if [[ $kind == release ]]; then
    codesign --timestamp --sign $identity $dmg
    xcrun notarytool submit $dmg --key $NOTARY_KEY --key-id $NOTARY_KEY_ID --issuer $NOTARY_ISSUER --wait
    xcrun stapler staple $dmg
    spctl --assess --type open --context context:primary-signature $dmg
fi
echo "Built $PWD/$dmg ($kind)"
