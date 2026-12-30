## Automatic search

When you add a book, the app looks it up in Audible's catalog through Audnexus. It fills in the book by itself only when the match is certain: the same ASIN, or the same title and author, and in both cases the same length. If two editions match equally well, or something does not fit, it asks you.

- It fills in what is empty. What you typed is never changed.
- The cover is replaced only when the new one is larger, and never one that you chose.
- **Revert** goes back to what the files said, and keeps your changes.

To search only when you ask, set **Details** to **On Demand** in Settings > Search Online.

## Searching by hand

Choose **Search Online…** (the globe, or ⇧⌘F). You can type a title, an author, an ASIN or a link to the book in Audible.

Each result shows its narrator and length, so you can tell editions apart. The length is the one of its chapters when they are known, because the one that the catalog gives can be hours off.

Below, **Now** is what your book has and **New** what the catalog has. Only what differs can be ticked, and what your book lacks is ticked already. The ASIN is one more detail, and brings the ISBN with it. Chapters are kept unless you choose the new names or times.

With several books selected, they are searched one after another and you confirm each one.

If a book is not found, try a shorter title or another **region**.

## ASIN and ISBN

Both are in the details and are saved in the file. The ASIN identifies the book in Audible. The ISBN is the one of the audiobook, not of the printed book.

A folder or file with the ASIN in its name, such as `Dune [B002V1OF70]`, is found directly.

## Covers

The size is below the cover, with a warning when it is under 1000 pixels.

- **Change…** opens a JPEG or PNG file. You can also drop an image, from Finder or from a web page, or paste it with ⌥⌘V.
- A right click copies or removes it.
- **Find a Better Cover…** asks the places that are turned on and shows what each one has, with its source and size. The largest is selected, but look at it: a larger image can be of another edition.

| Place | How it finds the book |
|---|---|
| Audible | By ASIN |
| Apple Books | By title and author |
| Libro.fm | By ISBN |

![The settings of the searches](https://raw.githubusercontent.com/juanra/audiobook-forge-mac/main/docs/images/settings-search.png)

Each place can be asked **When Added** (for every new book), **On Demand** (only with the button) or **Off**.

Images next to the audio are used too: those called `cover` or `folder` first. You can change the names in Settings > Chapters and Covers.
