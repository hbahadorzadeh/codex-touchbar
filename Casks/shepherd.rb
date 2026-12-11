cask "shepherd" do
  version "1.0.0"
  sha256 "39cc15f23f057548a8f4f80104623f29a1dbc1887497f4a06f812f412d70fda8"

  url "https://github.com/hbahadorzadeh/codex-touchbar/releases/download/v#{version}/Shepherd-macos-arm64.zip"
  name "Shepherd"
  desc "Menu-bar and Touch Bar navigator for Codex and Claude sessions"
  homepage "https://github.com/hbahadorzadeh/codex-touchbar"

  app "Shepherd.app"

  zap trash: ["/tmp/codex-touchbar.log"]
end
