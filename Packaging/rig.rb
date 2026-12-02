cask "rig" do
  version "1.0.0"
  sha256 "d20475080e817063e2ffaa562de2819ee49b122686bf82ca116fe00fe57f8104"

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
