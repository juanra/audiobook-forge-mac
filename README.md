<p align="center">
  <img src="docs/images/icon.png" alt="" width="128">
</p>

<h1 align="center">Audiobook Forge for Mac</h1>

<p align="center">
  <b>Your audiobooks, one file each, with chapters, cover and everything in its place.</b>
</p>

<p align="center">
  <a href="https://github.com/juanra/audiobook-forge-mac/releases/latest"><img src="https://img.shields.io/github/v/release/juanra/audiobook-forge-mac?label=release" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-black" alt="macOS 26 or later">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT license"></a>
  <a href="https://github.com/sponsors/juanra"><img src="https://img.shields.io/badge/sponsor-%E2%9D%A4-ea4aaa?logo=github-sponsors" alt="Sponsor"></a>
</p>

<p align="center">
  <img src="docs/images/hero.webp" width="100%" alt="Loose files in. Audiobooks out. The main window of Audiobook Forge among book covers">
</p>

You have the books. They are just in forty pieces, called "Track 01", without a cover. Drop the folder
on **Audiobook Forge** and get one audiobook that Apple Books and your favorite player understand.

Free, open source and made for the Mac.

**[Download the latest version](https://github.com/juanra/audiobook-forge-mac/releases/latest)**, or
install it with Homebrew:

```bash
brew tap juanra/tap
brew trust --cask juanra/tap/audiobook-forge
brew install --cask juanra/tap/audiobook-forge
```

<sub>macOS 26 or later. Signed and notarized by Apple. Built for Apple silicon and Intel, not tried on an Intel Mac yet.</sub>

## Convert many books at once

<p align="center">
  <img src="docs/images/convert.webp" width="100%" alt="Drop the whole shelf. Books being converted, waiting and finished in the same list">
</p>

One folder or a hundred. MP3, M4A and FLAC become M4B, several books at a time, and you get a notification
when they are done. Close the app and the list is still there when you come back.

<p align="center">
  <img src="docs/images/discs.webp" width="100%" alt="Two discs. One book. The files of the folders CD1 and CD2 in the chapters of one audiobook">
</p>

Old books come in discs. Folders like CD1 and CD2 become one audiobook, in order, and you can join any
other parts by hand.

## Every chapter gets its name

<p align="center">
  <img src="docs/images/listen.webp" width="100%" alt="Chapter 7 has a name. Names suggested after listening to a book, next to the ones it had">
</p>

<p align="center">
  <img src="docs/images/listen.gif" width="80%" alt="The app listens to ten chapters called Chapter 1 to Chapter 10, suggests a name for each, and the names are used in the book">
</p>

"Chapter 7" tells you nothing. The app listens to how each chapter begins and suggests its real name,
with the speech recognition of macOS. It is AI that runs on your Mac: no account, no API key, and the
audio never leaves it. You check the names before using them, and it can listen while you do something
else.

<p align="center">
  <img src="docs/images/epub.webp" width="100%" alt="Spelled like the book. Names as the app heard them, next to the same names written as in the EPUB">
</p>

Nobody can spell a name they have only heard. Put the EPUB in the folder of the book and the names are
written as the author wrote them. A playlist or a cue sheet can give the chapters too.

## Covers and details, found for you

<p align="center">
  <img src="docs/images/covers.webp" width="100%" alt="Better covers. The cover of a book next to the ones of Audible, Apple Books and Libro.fm, with their sizes">
</p>

Author, narrator, series, year, description. Audiobook Forge looks them up when you add a book, or
only when you ask. Is the cover small or blurry? Compare the ones from Audible, Apple Books and Libro.fm, with
their sizes, and keep the best.

<p align="center">
  <img src="docs/images/details.webp" width="100%" alt="You have the last word. The details of a book now and the ones that were found, with a box to tick for each">
</p>

When you search by hand, you see what the book has next to what was found and choose what to change. The
ASIN and the ISBN are saved in the file.

Already have M4B files? Fix their details, chapters and cover without touching the audio.

## Names and folders

<p align="center">
  <img src="docs/images/names.webp" width="100%" alt="Filed your way. The template editor, with an example of the resulting file name">
</p>

By author, by series, by year: write a template once and every finished book follows it. It can also
put an existing library in order, and shows you every move before it happens.

## At home on your Mac

<p align="center">
  <img src="docs/images/looks.webp" width="100%" alt="By day, and by night. The same window, half in light and half in dark">
</p>

Drag and drop, undo, keyboard shortcuts, light and dark. In English, Spanish, French, German, Italian,
Brazilian Portuguese, Japanese, Simplified Chinese and Korean.

## Where it comes from

About a year ago I wrote a [command line tool](https://github.com/juanra/audiobook-forge) to tidy up
my own audiobooks. Other people began to use it, report problems and send improvements. This app is
the natural next step: the same work, in a window, with nothing else to install.

On Linux or Windows? The command line tool is still maintained and works there.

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

Ideas, problems and translations are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) explains how to build
and test the app.

## License

[MIT](LICENSE)
