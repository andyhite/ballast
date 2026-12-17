# frozen_string_literal: true

# Release template: scripts/release fills in version and sha256. Do not install this file or update it by hand.
cask "ballast" do
  version "0.7.0"
  sha256 "3bd64ee2a3b7f16d9bea64c84e222796373a718b5a79d0e2c8350fc1109cc09b"

  url "https://github.com/andyhite/ballast/releases/download/v#{version}/Ballast.dmg"
  name "Ballast"
  desc "Tiling window manager"
  homepage "https://github.com/andyhite/ballast"

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :sequoia

  app "Ballast.app"

  uninstall quit: "io.github.andyhite.ballast"

  zap trash: [
    "~/.config/ballast",
    "~/Library/Application Support/Ballast",
    "~/Library/Caches/io.github.andyhite.ballast",
    "~/Library/Preferences/io.github.andyhite.ballast.plist",
  ]
end
