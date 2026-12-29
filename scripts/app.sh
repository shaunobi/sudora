#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
stage=${1:-reading}
app=Sudora.app
scripts/bundle.sh $stage $app
identity=$(security find-identity -v -p codesigning | awk '/Apple Development/ && !dev {dev=$2} /Developer ID Application/ && !id {id=$2} END {print dev ? dev : id}')
codesign --force --sign "${identity:--}" $app
touch $app
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f $app
mdimport $app
if pgrep -qf "/Sudora.app/Contents/MacOS/Sudora"; then echo "Quit and reopen Sudora to use the new build."; fi
echo "Built $PWD/$app ($stage)"
