# Contributing

## Build

Requires macOS 26 and Xcode 27.

```bash
open AudiobookForge.xcodeproj
```

The project signs with the maintainer's team. To build without it:

```bash
xcodebuild -project AudiobookForge.xcodeproj -scheme AudiobookForge -derivedDataPath .build/app \
    CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= PRODUCT_BUNDLE_IDENTIFIER=org.example.AudiobookForge build
```

`AudiobookForge.xcodeproj` is generated: change `project.yml` and run
[`xcodegen`](https://github.com/yonaskolb/XcodeGen), also after adding a file to `App`.

## Test

```bash
swift test
```

The tests need `ffmpeg` to generate their audio files, but no network. The app does not use it.

## How it is organized

- `Sources/ForgeEngine`: reads books and writes M4B files, on AVFoundation.
  1. `BookAnalyzer.analyze(folder:)` reads a folder and returns a `BookPlan`.
  2. The plan is edited: order, chapters, details, cover.
  3. `BookConverter.convert(_:to:)` executes it. The book is built in a hidden folder, checked, and
     only then moved into place.
- `Sources/ForgeModel`: the queue, editing with undo, online search and playback. It has no views.
- `App`: SwiftUI views, menus, Dock progress and notifications. No decisions are taken here.
- `Sources/forge-run`: the engine from the terminal.

```bash
swift run -c release forge-run                          # lists the options
swift run -c release forge-run <book folder>            # shows the plan
swift run -c release forge-run <book folder> <output folder>
```

Read [docs/design.md](docs/design.md) before changing how something behaves.

## Texts and languages

The texts are in `App/Localizable.xcstrings`, in nine languages. `CatalogTests` fails when one lacks
a text, a plural or a placeholder. No native speaker has reviewed the translations yet, so
corrections are very welcome.

In debug builds, any setting can be given for one launch, such as
`-appearance dark -AppleLanguages "(de)"`, and `-testSilently YES` keeps the app in the background.

## Documentation

`docs/wiki` is the source of the wiki: a workflow publishes it on every push to `main`, so edits made
in the wiki itself are lost. A change that a user can see updates it in the same commit.

## Release

For the maintainer. It uses the Apple Developer account signed in to Xcode.

1. Raise `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml`, run `xcodegen`, and add
   the version to `CHANGELOG.md`: What's New and the update window show that text.
2. `scripts/release.sh <new folder>` leaves a signed and notarized zip and the `appcast.xml` that
   leads to it. macOS asks for the password of the keychain, to sign the feed.
3. `gh release create v<version> <zip> <appcast.xml>`. Always with both, and never as a prerelease:
   the copies that are out read the `appcast.xml` of the latest release, and without it none finds
   an update. Do not edit the `appcast.xml`: it is signed, and the app refuses it if it changes.
4. Put the version and the SHA-256 that the script printed in `Casks/audiobook-forge.rb` of
   [homebrew-tap](https://github.com/juanra/homebrew-tap).
