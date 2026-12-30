cask "sudora" do
  version "20261230.051452"
  sha256 "84a8b462ad3688ff816ca69a40810b38088643f525397385ca7f2988416b2473"

  url "https://github.com/shaunobi/sudora/releases/download/#{version}/Sudora.dmg"
  name "Sudora"
  desc "Keyboard-first mail client"
  homepage "https://github.com/shaunobi/sudora"

  depends_on arch: :arm64
  depends_on macos: :tahoe

  app "Sudora.app"
end
