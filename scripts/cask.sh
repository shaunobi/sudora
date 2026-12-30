#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
version=$(plutil -extract CFBundleVersion raw .build/installer/Sudora.app/Contents/Info.plist)
sum=$(shasum -a 256 .build/Sudora.dmg | cut -d " " -f 1)
cat <<CASK
cask "sudora" do
  version "$version"
  sha256 "$sum"

  url "${1:-https://github.com/shaunobi/sudora/releases/download/#{version\}/Sudora.dmg}"
  name "Sudora"
  desc "Keyboard-first mail client"
  homepage "https://github.com/shaunobi/sudora"

  depends_on arch: :arm64
  depends_on macos: :tahoe

  app "Sudora.app"
end
CASK
