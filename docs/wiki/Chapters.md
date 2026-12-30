## Where they come from

**Chapters from** is above the list. It says where the current chapters come from and lets you choose others:

| Source | What it is |
|---|---|
| **File Names** | One chapter for each file, named like the file |
| **File Tags** | One chapter for each file, named by its title tag |
| **Chapters in the Files** | The ones that an M4B, M4A or MP3 already has |
| **A playlist or cue sheet** | M3U, M3U8 or CUE files found with the book |
| **From a File…** | A playlist, a cue sheet, a text file or an EPUB, from anywhere |
| **Internet** | The ones in the catalog, after a search |
| **Names Heard** | What the narrator says, after listening |
| **One Chapter** | The whole book |

Each source keeps your changes to its list, so you can go from one to another and back. **Discard Changes to Chapters** returns to the original.

Files that already have chapters keep them. For the others, the tags are used only when every file has a title and all of them differ.

## Editing them

- **Rename:** select a chapter and press Return. Esc brings the previous name back.
- **Move:** drag it, or press ⌥⌘↑ and ⌥⌘↓. The audio moves with it.
- **Leave out:** untick it, or press ⇧⌘E. That part will not be in the book.
- **Play:** press the triangle, or Space.

Order and ticks apply to the audio, not only to the marks: the list is exactly what you will hear.

## Listen for the Names

Many audiobooks only have "Chapter 1", "Chapter 2"… The app can listen to how each chapter begins and propose its name.

1. Choose **Listen for the Names…** (the ear in the toolbar).
2. If the app does not know the language of the book, choose it. The first time with a language, macOS may need to download its speech model: press **Download**.
3. Review what was heard. The play button lets you check each one.
4. Tick the names you want and press **Use … Names**. The box above the list ticks or unticks all of them.

Listening can take a while. **Continue in Background** hides the window, and the ear in the toolbar brings it back. A book that you are reviewing is not converted until you finish with it.

Names that the app is not sure about are marked and start unticked. It also recognizes openings such as "Opening Credits", "Introduction" or "Preface", which often push the numbers off by one.

Everything happens on your Mac. The audio is not sent anywhere.

### Written as in the EPUB

Speech recognition does not know how the author spells a name. If you have the EPUB, the app uses its table of contents to write what it heard:

- Put the EPUB in the folder of the book, or
- choose an **EPUB folder** in Settings > Chapters and Covers. The one with the same title and author is used, or
- choose **From a File…** or **Paste Contents** in the window itself.

EPUBs are only read, never changed.

## From a text file

One name in each line:

```
Opening Credits
Chapter 1: The Ticket
Chapter 2: Smoke
```

With times:

```
0:00:00 Opening Credits
0:01:12 Chapter 1: The Ticket
0:24:40 Chapter 2: Smoke
```

Or in the format of many chapter editors:

```
CHAPTER1=00:00:00.000
CHAPTER1NAME=Opening Credits
CHAPTER2=00:01:12.000
CHAPTER2NAME=Chapter 1: The Ticket
```

You can choose to use only the names, or the names and the times.

## From the internet

They come with the search of the book. When the number of chapters is the same, only the names are used. When your book is one long file, it can be divided at the times of the catalog. The app moves each cut to the nearest pause in your audio, so no word is cut in half, and tells you when the lengths do not fit.
