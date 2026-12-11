#!/bin/zsh
set -euo pipefail

repo_dir=${0:A:h:h}
cd "$repo_dir"

cache_dir=$(mktemp -d /private/tmp/shepherd-build.XXXXXX)
trap 'rm -rf "$cache_dir"' EXIT

swiftc -O -target arm64-apple-macosx13.0 -module-cache-path "$cache_dir" -framework AppKit Sources/CodexTouchBar/*.swift -o "$cache_dir/Shepherd"

app_dir="$repo_dir/Shepherd.app"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources"
cp "$cache_dir/Shepherd" "$app_dir/Contents/MacOS/Shepherd"
cp Info.plist "$app_dir/Contents/Info.plist"
cp Assets/Shepherd.png "$app_dir/Contents/Resources/"
cp Assets/shepherd-dog-0.png Assets/shepherd-dog-1.png Assets/shepherd-dog-2.png Assets/shepherd-dog-3.png "$app_dir/Contents/Resources/"
cp Assets/codex-pixel.png Assets/claude-pixel.png "$app_dir/Contents/Resources/"
printf 'APPL????' > "$app_dir/Contents/PkgInfo"
codesign --force --deep --sign - --timestamp=none "$app_dir" >/dev/null

echo "Built $app_dir"
