#!/bin/zsh
# ./build.sh            → dist/ServerBar.app
# ./build.sh install    → also copies it to ~/Applications, (re)launches it and links the `serverbar` command
#                         into ~/.local/bin. Running servers are not affected.
set -euo pipefail
cd "${0:A:h}"

xcrun swift build -c release --product ServerBar
app=dist/ServerBar.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$(xcrun swift build -c release --show-bin-path)/ServerBar" "$app/Contents/MacOS/"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>fr.alexissoto.serverbar</string>
  <key>CFBundleName</key><string>ServerBar</string>
  <key>CFBundleExecutable</key><string>ServerBar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleDevelopmentRegion</key><string>fr</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$app"

if [[ "${1:-}" == install ]]; then
  target=~/Applications/ServerBar.app
  mkdir -p ~/Applications
  pkill -x ServerBar && sleep 1 || true
  rm -rf "$target"
  cp -R "$app" "$target"
  open "$target"
  echo "✔ $target"
  command=~/.local/bin/serverbar
  mkdir -p ~/.local/bin
  if [[ -e "$command" && ! -L "$command" ]]; then
    echo "⚠ $command existe déjà : commande non installée"
  else
    ln -sfn "$target/Contents/MacOS/ServerBar" "$command"
    echo "✔ $command"
  fi
else
  echo "✔ $app"
fi
