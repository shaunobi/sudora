#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
export SUDORA_STAGE=${1:-reading}
swift build -c release --product Sudora --scratch-path ".build/app-$SUDORA_STAGE"
app=Sudora.app
mkdir -p $app/Contents/MacOS $app/Contents/Resources
cp Icon/Sudora.icns $app/Contents/Resources/Sudora.icns
rm -f $app/Contents/MacOS/Sudora
cp ".build/app-$SUDORA_STAGE/release/Sudora" $app/Contents/MacOS/Sudora
cat > $app/Contents/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>app.sudora.Sudora</string>
    <key>CFBundleName</key><string>Sudora</string>
    <key>CFBundleIconFile</key><string>Sudora</string>
    <key>CFBundleExecutable</key><string>Sudora</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>CFBundleVersion</key><string>BUILD</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAppTransportSecurity</key>
    <dict><key>NSAllowsArbitraryLoadsInWebContent</key><true/></dict>
    <key>CFBundleURLTypes</key>
    <array><dict>
        <key>CFBundleURLName</key><string>Email address</string>
        <key>CFBundleURLSchemes</key><array><string>mailto</string></array>
    </dict></array>
</dict>
</plist>
PLIST
plutil -replace CFBundleVersion -string $(date +%Y%m%d.%H%M%S) $app/Contents/Info.plist
identity=$(security find-identity -v -p codesigning | awk '/Apple Development/ && !dev {dev=$2} /Developer ID Application/ && !id {id=$2} END {print dev ? dev : id}')
codesign --force --sign "${identity:--}" $app
touch $app
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f $app
mdimport $app
if pgrep -qf "/Sudora.app/Contents/MacOS/Sudora"; then echo "Quit and reopen Sudora to use the new build."; fi
echo "Built $PWD/$app ($SUDORA_STAGE)"
