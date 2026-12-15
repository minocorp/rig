cask "rig" do
  version "2.1.0"
  sha256 "65f808b40a1da8511444b73c5b34fee3a4b70dff0d4569659a8f1f564a853403"

  url "https://github.com/minocorp/rig/releases/download/v#{version}/Rig-#{version}.dmg"
  name "Rig"
  desc "Modular macOS system utilities in a single native app"
  homepage "https://rig.minocorp.io"

  auto_updates true
  depends_on macos: ">= :tahoe"

  app "Rig.app"

  zap trash: [
    "~/Library/Application Support/Rig",
    "~/Library/Caches/ai.minocorp.rig",
    "~/Library/Preferences/ai.minocorp.rig.plist",
  ]
end
