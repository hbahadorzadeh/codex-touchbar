cask "shepherd" do
  version "0.1.0"
  sha256 :no_check

  url "https://github.com/hbahadorzadeh/codex-touchbar/releases/download/v#{version}/Shepherd-macos-arm64.zip"
  name "Shepherd"
  desc "Menu-bar and Touch Bar navigator for Codex and Claude sessions"
  homepage "https://github.com/hbahadorzadeh/codex-touchbar"

  app "Shepherd.app"

  zap trash: ["/tmp/codex-touchbar.log"]
end
