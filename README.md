# Shepherd

A small native macOS menu-bar app that puts Codex and Claude session navigation in the MacBook Pro Touch Bar.

It discovers running `codex` processes, shows the working directory and a best-effort process state (`Active`, `Idle`, or `Stopped`), and provides previous/next controls in the Touch Bar.

## Run

```sh
swift run
```

The app stays in the menu bar and does not open a window at launch. It uses an animated pixel-art shepherd-dog icon. Click the icon and choose `Show sessions in Touch Bar` when you want to use the session controls.

For personal-use builds on Touch Bar MacBook Pro models, the app also attempts to install the dog button into the persistent Control Strip using private macOS APIs. This is intentionally not suitable for Mac App Store distribution and may stop working if Apple changes those private symbols.

For a normal macOS app bundle, use:

```sh
zsh scripts/package-app.sh
open Shepherd.app
```

For verbose process-discovery diagnostics:

```sh
"$PWD/Shepherd.app/Contents/MacOS/Shepherd" --verbose
tail -f /tmp/codex-touchbar.log
```

## Homebrew

Shepherd is packaged as a Homebrew Cask because it is a native `.app` rather than a command-line-only binary. The included cask is intended for a personal tap:

```sh
brew tap hbahadorzadeh/codex-touchbar https://github.com/hbahadorzadeh/codex-touchbar
brew install --cask hbahadorzadeh/codex-touchbar/shepherd
```

The release workflow publishes `Shepherd-macos-arm64.zip` when a `v*` tag is pushed. Before publishing a public tap or submitting to Homebrew Cask, replace `sha256 :no_check` in `Casks/shepherd.rb` with the SHA-256 of that immutable release archive, then run `brew audit --new --cask shepherd`.

## Package as an app

Session monitoring uses Codex's local app-server `thread/list` status data when available, with process/turn-history fallback. Claude Code sessions are read through `claude agents --json`. The app does not inspect conversation content or send commands to a session.
