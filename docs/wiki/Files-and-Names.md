![The settings of the files](https://raw.githubusercontent.com/juanra/audiobook-forge-mac/main/docs/images/settings-files.png)

## Where books go

In Settings > Files, **Save in**:

- **The chosen folder** (the default): all finished books go there. **Subfolders** can sort them by author, series and title.
- **Next to the original:** each book stays in its own folder. macOS only allows it where you gave the app access, which means the folder that you added. Elsewhere the chosen folder is used.

## Books that already are M4B

**Update the Original** (the default) changes the file and moves it to where finished books go, with its new name. The new file is complete and checked before the old one is removed. If the old one cannot be removed, the app says so.

**Save a Copy** leaves the original alone.

## Naming files

The name is in the inspector, on the right, where you can type another. The menu next to it (**Aa**) chooses a template for that book, and **File name** in Settings chooses the one for all.

You can write your own: Settings > Files > **New Template…**

| Token | Example |
|---|---|
| `{title}` | The Tide House |
| `{fulltitle}` | The Tide House: A Novel |
| `{author}` | Lena Farrow |
| `{narrator}` | Owen Pike |
| `{series}` | Harbour |
| `{number}` | 2 |
| `{year}` | 2021 |
| `{genre}` | Fiction |
| `{publisher}` | |
| `{asin}` | |
| `{isbn}` | |

A `/` makes folders:

```
{author}/{series}/{number} - {title}
{author}/{title} ({year}) [{asin}]
```

When a book lacks a value, its brackets and separators go with it: without a year, `{title} ({year})` gives just the title. With several genres, the first is used.

When a template has folders, the **Subfolders** setting is not used.

A book that is finished can be renamed too: change its file name and press Return.

## If the file exists

| Choice | What happens |
|---|---|
| **Replace the Same Book** (default) | Replaces it only when it is certain that it is the same book, with a similar length. Otherwise both are kept and the new one gets a number. |
| **Ask** | The book waits for your answer. |
| **Skip the Book** | Nothing is done. |
| **Keep Both** | The new one gets a number. |
| **Always Replace** | The file is replaced, whatever it is. |

## Quality

**Original** copies audio that is already AAC when it can, with no loss, and encodes the rest at a similar size. The others go from 64 kbps mono to 256 kbps stereo. A size above the source does not make it sound better.

Audio is only copied when every file is AAC with the same sample rate and channels. If a few files are different, the whole book is encoded, and their names are shown under **Quality**. Leave them out or replace them to have the rest copied.

**Even volume** makes every file of a book equally loud. The audio has to be encoded again, so it is off by default.

## M4B or M4A

It is the same file with another extension. M4B is what players recognize as an audiobook.
