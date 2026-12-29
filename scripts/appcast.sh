#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
folder=.build/appcast
rm -rf $folder
mkdir -p $folder
cp .build/Sudora.dmg $folder/
.build/app-full/artifacts/sparkle/Sparkle/bin/generate_appcast --ed-key-file - --download-url-prefix ${1:?} --maximum-deltas 0 $folder
grep -q sparkle:edSignature $folder/appcast.xml
