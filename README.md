<p align="center">
  <img src="docs/images/icon.png" alt="" width="128">
</p>

<h1 align="center">Audiobook Forge for Mac</h1>

<p align="center">
  <b>Turn folders of audio files into one M4B audiobook with chapters, details and cover.</b>
</p>

<p align="center">
  <a href="https://github.com/juanra/audiobook-forge-mac/releases/latest"><img src="https://img.shields.io/github/v/release/juanra/audiobook-forge-mac?label=release" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-black" alt="macOS 26 or later">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT license"></a>
  <a href="https://github.com/sponsors/juanra"><img src="https://img.shields.io/badge/sponsor-%E2%9D%A4-ea4aaa?logo=github-sponsors" alt="Sponsor"></a>
</p>

![The main window: books on the left, chapters in the middle, details on the right](docs/images/main-light.png)

A native Mac app, written in Swift on Apple's own audio frameworks. It needs neither FFmpeg nor
any other tool. It is the companion of the
[audiobook-forge](https://github.com/juanra/audiobook-forge) command line tool.

## Install

```bash
brew install --cask juanra/tap/audiobook-forge
```

Or download the zip from the [latest release](https://github.com/juanra/audiobook-forge-mac/releases/latest),
unzip it and move **Audiobook Forge** to Applications. The app is signed and notarized by Apple.

Requires macOS 26 or later.

## What it does

- **Converts** folders of MP3, M4A or FLAC files into one M4B. Audio that is already AAC is copied
  without losing quality when it can be.
- **Updates M4B files you already have**: new details, cover and chapters, with the same audio.
- **Finds the details, cover and chapters online**, when you add a book or only when you ask.
- **Names chapters by listening** to how each one begins. The audio never leaves your Mac.
- **Takes chapters** from file names, tags, playlists, cue sheets, text files and EPUBs.
- **Compares covers** from Audible, Apple Books and Libro.fm, with their sizes.
- **Names the files your way**, with templates such as `{author}/{series}/{title}`.
- **Processes many books at once**, keeps the list when you quit, and can tell you when it ends.
- Speaks English, Spanish, French, German, Italian, Brazilian Portuguese, Japanese, Simplified
  Chinese and Korean, in light and dark.

![The same window in dark](docs/images/main-dark.png)

## Start in a minute

1. Drop one or more folders on the window. Each folder is a book.
2. Look at the chapters and the details. Change what you want.
3. Press **Convert**. The first time, choose where finished books go.

> **Already have M4B files?** The app updates the original by default: it changes its details and
> moves it to your folder for finished books. To leave the original alone, choose **Save a Copy** in
> Settings > Files.

## User guide

The [wiki](https://github.com/juanra/audiobook-forge-mac/wiki) explains everything in detail:

- [Installation](https://github.com/juanra/audiobook-forge-mac/wiki/Installation)
- [Getting started](https://github.com/juanra/audiobook-forge-mac/wiki/Getting-Started)
- [Chapters](https://github.com/juanra/audiobook-forge-mac/wiki/Chapters)
- [Details and covers](https://github.com/juanra/audiobook-forge-mac/wiki/Details-and-Covers)
- [Files and names](https://github.com/juanra/audiobook-forge-mac/wiki/Files-and-Names)
- [Settings](https://github.com/juanra/audiobook-forge-mac/wiki/Settings)
- [Keyboard shortcuts](https://github.com/juanra/audiobook-forge-mac/wiki/Keyboard-Shortcuts)
- [Privacy](https://github.com/juanra/audiobook-forge-mac/wiki/Privacy)
- [Troubleshooting](https://github.com/juanra/audiobook-forge-mac/wiki/Troubleshooting)

## Online services

The app is not affiliated with Audible, Audnexus, Apple Books or Libro.fm. What they answer belongs
to them and is subject to their terms. Everything online can be turned off or left on demand in
Settings > Search Online, and the app converts books without a connection.

Use it with audiobooks you have the right to convert. It does not remove copy protection.

## Support

If Audiobook Forge is useful to you, consider sponsoring its development:

[![Sponsor](https://img.shields.io/badge/Sponsor-❤-ea4aaa?style=for-the-badge&logo=github-sponsors)](https://github.com/sponsors/juanra)

Found a problem? [Open an issue](https://github.com/juanra/audiobook-forge-mac/issues).

## Contributing

[CONTRIBUTING.md](CONTRIBUTING.md) explains how to build, test and release the app, and
[docs/design.md](docs/design.md) why it works the way it does.

## License

[MIT](LICENSE)
