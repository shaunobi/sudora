#!/bin/zsh
set -euo pipefail
app=${1:?}
sparkle=$app/Contents/Frameworks/Sparkle.framework
for part in $sparkle/Versions/B/Autoupdate $sparkle/Versions/B/Updater.app $sparkle $app; do
    codesign --force --sign "${2:--}" ${@:3} $part
done
codesign --verify --deep --strict $app
