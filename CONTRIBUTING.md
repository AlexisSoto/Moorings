# Contributing

Bug reports, ideas and pull requests are welcome, in English or in French.

For anything larger than a fix, open an issue first: it saves you from writing something that does not fit.
Security problems do not go in issues: see [SECURITY.md](SECURITY.md).

## Build

Xcode 26 or later (the icon needs its `actool`). No other dependency.

```sh
./build.sh                  # dist/Moorings.app
./build.sh install          # replaces /Applications/Moorings.app, reopens it, links the moorings command
./build.sh dmg              # dist/Moorings-<version>.dmg, universal
xcrun swift test --parallel
```

The test that covers fish is skipped when fish is not installed. `FISH=/path/to/fish` points to one.

To try a change without touching your own settings, give the command another config:

```sh
MOORINGS_CONFIG=/tmp/moorings.json dist/Moorings.app/Contents/MacOS/Moorings list
```

`moorings render menu.png [open | follow | search <words> | activity <project> | settings [project]]` draws a page of the app to a file, handy to check a view or to illustrate a pull request. It shows your own projects: look at the image before sharing it.

## Layout

| Folder | Content |
| --- | --- |
| `Sources/MooringsCore` | Everything that can be tested without a window: processes, git, projects, launching, activity, quotas. |
| `Sources/Moorings` | The app (SwiftUI and AppKit) and the `moorings` command, in one binary. |
| `Tests/MooringsCoreTests` | Tests of `MooringsCore`. |
| `Resources` | Icon (Icon Composer) and translations. |
| `scripts` | Used by `build.sh`. |

## Rules of the code

- **Texts are in French in the code**, the language Moorings was written in, and that text is the translation key: as is in a view (`Text("…")`), with `tr("…")` elsewhere. The other languages are in `Resources/{en,es,zh-Hans}.lproj/Localizable.strings`. `build.sh` fails when a translation is missing or no longer used. If you do not speak French, write what you can and say so in the pull request.
- **Never lose the user's work.** No git command with `--force`, no `checkout`, `stash` or `fetch`. Stopping targets the processes of one server, not a process group.
- **A repository is hostile until it is followed.** Read its files with `Support.contents`, which bounds the size and leaves out anything but plain files. Do not put a name found in it into a command without `isPlain`, and run nothing it contains.
- Comments say why, not what. Keep them short.
- A change of behaviour comes with a test, and with a line in both guides (`docs/guide.md`, `docs/guide.fr.md`).
- No new dependency without discussing it first.

## Pull requests

One subject per pull request. A commit message starts with a line that tells what changes for the user, then explains why if it is not obvious.

CI runs the tests and the build on macOS. Both must pass.

## Release

For maintainers. macOS blocks an app that is not notarised, which takes a paid Apple Developer account, a “Developer ID Application” certificate, and credentials kept in the keychain by `xcrun notarytool store-credentials moorings`.

1. Set `version` in `build.sh` and date the section of `CHANGELOG.md`.
2. Build, sign and notarise:

   ```sh
   MOORINGS_IDENTITY="Developer ID Application: …" MOORINGS_NOTARY=moorings ./build.sh dmg
   ```

3. Check what others will get: `spctl -a -vv -t open --context context:primary-signature dist/Moorings-<version>.dmg`.
4. Tag `v<version>` and attach the DMG to the GitHub release of that name.
5. `dist/moorings.rb`, written by the script, is the Homebrew cask of that version, for a tap.
