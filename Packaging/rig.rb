cask "rig" do
  version "2.3.0"
  sha256 "e4fc3a9a138c9d834a005f729158a4042281091a4481fbb51df7e013e1561d26"

  url "https://github.com/minocorp/rig/releases/download/v#{version}/Rig-#{version}.dmg"
  name "Rig"
  desc "Modular macOS system utilities in a single native app"
  homepage "https://tryrig.app"

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: ">= :tahoe"

  app "Rig.app"

  zap trash: [
    "~/Library/Application Support/Rig",
    "~/Library/Caches/ai.minocorp.rig",
    "~/Library/Preferences/ai.minocorp.rig.plist",
  ]
end
