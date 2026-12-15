cask "rig" do
  version "2.2.0"
  sha256 "f053f61b8fcc77f7cc0dfa87354f0a823e0be63ac7263c35196c4a3ed3929a77"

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
