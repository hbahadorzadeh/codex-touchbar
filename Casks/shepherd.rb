cask "shepherd" do
  version "1.0.1"
  sha256 "dfd60e69e9b3aa76a3fad173ad158a95e34866b007d2f1a01e0d444166e6e59f"

  url "https://github.com/hbahadorzadeh/codex-touchbar/releases/download/v#{version}/Shepherd-macos-arm64.zip"
  name "Shepherd"
  desc "Menu-bar and Touch Bar navigator for Codex and Claude sessions"
  homepage "https://github.com/hbahadorzadeh/codex-touchbar"

  app "Shepherd.app"

  zap trash: ["/tmp/codex-touchbar.log"]
end
