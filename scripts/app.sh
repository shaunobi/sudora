#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
export SUDORA_STAGE=${1:-reading}
swift build -c release --product Sudora --scratch-path ".build/app-$SUDORA_STAGE"
app=Sudora.app
if pgrep -qf "^$PWD/$app/Contents/MacOS/Sudora"; then
    echo "Sudora is open. Quit it, then run this again." >&2
    exit 1
fi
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
    <key>CFBundleVersion</key><string>1</string>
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
codesign --force --sign - $app
touch $app
echo "Built $PWD/$app ($SUDORA_STAGE)"
