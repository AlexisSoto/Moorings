#!/bin/zsh
# ./build.sh            → dist/Moorings.app
# ./build.sh dmg        → also packs it into dist/Moorings-<version>.dmg
# ./build.sh install    → also copies it to /Applications, (re)launches it and links the `moorings` command
#                         into ~/.local/bin. Running servers are not affected.
#
# To hand the DMG to others, macOS wants it signed and notarised (paid Apple Developer account):
#   MOORINGS_IDENTITY="Developer ID Application: …" MOORINGS_NOTARY=<notarytool keychain profile> ./build.sh dmg
# It then also writes dist/moorings.rb, the Homebrew cask of that version.
set -euo pipefail
cd "${0:A:h}"

version=1.0
mode="${1:-}"
[[ "$mode" == (|dmg|install) ]] || { echo "Usage: ./build.sh [dmg|install]" >&2; exit 1 }

identity="${MOORINGS_IDENTITY:-}"
notary="${MOORINGS_NOTARY:-}"
[[ -z "$notary" || -n "$identity" ]] || { echo "✖ MOORINGS_NOTARY also needs MOORINGS_IDENTITY" >&2; exit 1 }

# Both kinds of Mac for others, this one only when it is for here.
build=(-c release --product Moorings)
[[ "$mode" != dmg ]] || build+=(--arch arm64 --arch x86_64)
# The compiler lists the texts it meets, to know which ones lack a translation. It skips the files it has already
# compiled, so each kind of build has its own list.
[[ "$mode" == dmg ]] && texts="$PWD/.build/texts/universal" || texts="$PWD/.build/texts/native"
mkdir -p "$texts"
xcrun swift build $build -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc "$texts"
# French is the language of the code.
for strings in Resources/*.lproj/Localizable.strings(N); do
  [[ "$strings" != Resources/fr.lproj/* ]] || continue
  xcrun python3 scripts/check-strings.py "$texts" "$strings"
done
app=dist/Moorings.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(xcrun swift build $build --show-bin-path)/Moorings" "$app/Contents/MacOS/"
cp -R Resources/*.lproj "$app/Contents/Resources/"
# Assets.car holds the icon for macOS 26 and later (dark, tinted), Moorings.icns the one for older versions.
xcrun actool "$PWD/Resources/Moorings.icon" --compile "$PWD/$app/Contents/Resources" --app-icon Moorings --platform macosx \
  --minimum-deployment-target 14.0 --output-partial-info-plist "$(mktemp)" --errors --warnings > /dev/null
# actool succeeds even when it produced nothing.
[[ -f "$app/Contents/Resources/Assets.car" && -f "$app/Contents/Resources/Moorings.icns" ]] || { echo "✖ Icon not compiled (needs Xcode 26)" >&2; exit 1 }
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>fr.alexissoto.moorings</string>
  <key>CFBundleName</key><string>Moorings</string>
  <key>CFBundleExecutable</key><string>Moorings</string>
  <key>CFBundleIconFile</key><string>Moorings</string>
  <key>CFBundleIconName</key><string>Moorings</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
signature=(--sign -)
[[ -z "$identity" ]] || signature=(--options runtime --timestamp --sign "$identity")
codesign --force $signature "$app"
echo "✔ $app"

if [[ "$mode" == dmg ]]; then
  dmg="dist/Moorings-$version.dmg"
  staging=$(mktemp -d)
  trap 'rm -rf "$staging"' EXIT
  if [[ -n "$notary" ]]; then
    # The app needs its own ticket: once copied out of the DMG, it may first be opened offline.
    ditto -c -k --keepParent "$app" "$staging/Moorings.zip"
    xcrun notarytool submit "$staging/Moorings.zip" --keychain-profile "$notary" --wait
    # Fails when Apple refused it.
    xcrun stapler staple "$app"
    rm "$staging/Moorings.zip"
  fi
  cp -R "$app" "$staging/"
  ln -s /Applications "$staging/Applications"
  hdiutil create -volname Moorings -srcfolder "$staging" -format UDZO -ov -quiet "$dmg"
  if [[ -n "$notary" ]]; then
    codesign --force --timestamp --sign "$identity" "$dmg"
    xcrun notarytool submit "$dmg" --keychain-profile "$notary" --wait
    xcrun stapler staple "$dmg"
    cat > dist/moorings.rb <<CASK
cask "moorings" do
  version "$version"
  sha256 "$(shasum -a 256 "$dmg" | cut -d' ' -f1)"

  url "https://github.com/AlexisSoto/moorings/releases/download/v#{version}/Moorings-#{version}.dmg"
  name "Moorings"
  desc "Dev servers of every git worktree, in the menu bar"
  homepage "https://github.com/AlexisSoto/moorings"

  depends_on macos: ">= :sonoma"

  app "Moorings.app"
  binary "#{appdir}/Moorings.app/Contents/MacOS/Moorings", target: "moorings"
end
CASK
    echo "✔ dist/moorings.rb"
  fi
  echo "✔ $dmg"
elif [[ "$mode" == install ]]; then
  target=/Applications/Moorings.app
  pkill -x Moorings && sleep 1 || true
  rm -rf "$target"
  cp -R "$app" "$target"
  open "$target"
  echo "✔ $target"
  command=~/.local/bin/moorings
  mkdir -p ~/.local/bin
  if [[ -e "$command" && ! -L "$command" ]]; then
    echo "⚠ $command already exists: command not installed"
  else
    ln -sfn "$target/Contents/MacOS/Moorings" "$command"
    echo "✔ $command"
  fi
fi
