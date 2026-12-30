#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
if [[ -z ${GITHUB_ACTIONS:-} ]]; then echo "This replaces the installed Sudora, so it only runs on GitHub." >&2; exit 1; fi
work=$(mktemp -d)
tap=$work/tap
app=/Applications/Sudora.app
export SUDORA_HOME=$work/home
version() { plutil -extract CFBundleVersion raw $1/Contents/Info.plist }
publish() {
    scripts/installer.sh
    cp .build/Sudora.dmg $work/$1.dmg
    scripts/cask.sh file://$work/$1.dmg > $tap/Casks/sudora.rb
    git -C $tap add .
    git -C $tap -c user.name=Test -c user.email=test@example.com commit -qm $1
}
git init -q -b main $tap
mkdir $tap/Casks
publish first
brew tap shaunobi/tap $tap
brew style shaunobi/tap/sudora
brew install --cask shaunobi/tap/sudora
old=$(version $app)
publish second
new=$(version .build/installer/Sudora.app)
[[ $old != $new ]]
xattr -dr com.apple.quarantine $app
env -i HOME=$HOME USER=$USER PATH=/usr/bin:/bin:/usr/sbin:/sbin SUDORA_HOME=$SUDORA_HOME $app/Contents/MacOS/Sudora &
sudora=$!
trap 'cat $SUDORA_HOME/updates.log; kill $sudora 2>/dev/null || true' EXIT
for i in {1..180}; do
    sleep 1
    if [[ $(version $app 2>/dev/null) == $new ]] && ! pgrep -qf "brew.rb upgrade"; then break; fi
done
[[ $(version $app) == $new ]]
kill -0 $sudora
codesign --verify --strict $app
test -f $SUDORA_HOME/mail.sqlite
echo "Homebrew replaced $old with $new while Sudora stayed open"
kill $sudora
xattr -dr com.apple.quarantine $app
$app/Contents/MacOS/Sudora &
sudora=$!
sleep 5
kill -0 $sudora
