#!/bin/zsh
# ./build.sh            → dist/Vigie.app
# ./build.sh dmg        → also packs it into dist/Vigie-<version>.dmg
# ./build.sh install    → also copies it to /Applications, (re)launches it and links the `vigie` command
#                         into ~/.local/bin. Running servers are not affected.
set -euo pipefail
cd "${0:A:h}"

version=1.0
mode="${1:-}"
[[ "$mode" == (|dmg|install) ]] || { echo "Usage : ./build.sh [dmg|install]" >&2; exit 1 }

xcrun swift build -c release --product Vigie
app=dist/Vigie.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(xcrun swift build -c release --show-bin-path)/Vigie" "$app/Contents/MacOS/"
# Assets.car holds the icon for macOS 26 and later (dark, tinted), Vigie.icns the one for older versions.
xcrun actool "$PWD/Resources/Vigie.icon" --compile "$PWD/$app/Contents/Resources" --app-icon Vigie --platform macosx \
  --minimum-deployment-target 14.0 --output-partial-info-plist "$(mktemp)" --errors --warnings > /dev/null
# actool succeeds even when it produced nothing.
[[ -f "$app/Contents/Resources/Assets.car" && -f "$app/Contents/Resources/Vigie.icns" ]] || { echo "✖ Icône non compilée (Xcode 26 requis)" >&2; exit 1 }
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>fr.alexissoto.vigie</string>
  <key>CFBundleName</key><string>Vigie</string>
  <key>CFBundleExecutable</key><string>Vigie</string>
  <key>CFBundleIconFile</key><string>Vigie</string>
  <key>CFBundleIconName</key><string>Vigie</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>CFBundleDevelopmentRegion</key><string>fr</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$app"
echo "✔ $app"

if [[ "$mode" == dmg ]]; then
  dmg="dist/Vigie-$version.dmg"
  staging=$(mktemp -d)
  trap 'rm -rf "$staging"' EXIT
  cp -R "$app" "$staging/"
  ln -s /Applications "$staging/Applications"
  hdiutil create -volname Vigie -srcfolder "$staging" -format UDZO -ov -quiet "$dmg"
  echo "✔ $dmg"
elif [[ "$mode" == install ]]; then
  target=/Applications/Vigie.app
  pkill -x Vigie && sleep 1 || true
  rm -rf "$target"
  cp -R "$app" "$target"
  open "$target"
  echo "✔ $target"
  command=~/.local/bin/vigie
  mkdir -p ~/.local/bin
  if [[ -e "$command" && ! -L "$command" ]]; then
    echo "⚠ $command existe déjà : commande non installée"
  else
    ln -sfn "$target/Contents/MacOS/Vigie" "$command"
    echo "✔ $command"
  fi
fi
