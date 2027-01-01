# Changelog

## 0.1.1

- Fixes a likely cause of the app closing when a book opens: the middle column could keep changing its minimum height while macOS measured the window.
- When a few files keep a book from being copied without encoding it, their names are shown under Quality.

Thanks to @raygan for reporting it with two crash logs (#1).

## 0.1.0

First release.

- Converts folders of MP3, M4A or FLAC files into one M4B with chapters, details and cover.
- Updates finished M4B files without touching their audio.
- Finds details, chapters and covers online, when a book is added or on demand.
- Listens for the names of the chapters, on the Mac and in the background.
- Takes chapters from tags, file names, playlists, cue sheets, text files and EPUBs.
- Names files from templates.
- Library folder, organizing a library, even volume and optional notifications.
- Updates itself, if you let it.
- Nine languages.
