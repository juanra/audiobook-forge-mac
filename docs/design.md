# Design notes

What was decided while building the app, and why. The guide for using it is the
[wiki](https://github.com/juanra/audiobook-forge-mac/wiki).

## Decisions

- Native engine on Apple's audio frameworks, without FFmpeg or AtomicParsley.
- Minimum macOS 26: it is the first with the async reader and writer API the engine
  uses, and with Liquid Glass for the interface.
- Files with chapters keep them. For the others, chapter titles come from the files'
  own titles only when every file has one and all differ; otherwise from the file
  names, for all of them.
- Online details come from Audnexus, with Audible's catalog search to find the book, as in
  the CLI. The app is not affiliated with any of the services it asks. Each one can be turned
  off or left on demand in Settings, and only the title, the author, the ASIN or the ISBN is sent.
- Shape of the plan: one flat list of chapters, each made of one or more ranges of source
  files. More than one is needed when a chapter from the catalog begins in one long file
  and ends in the next; its mark goes at the first.
  Order and exclusion apply to the audio, not only to the marks, so the list is
  exactly what will be heard. Moving or excluding a file is doing so with its chapters.
  The alternative, files that contain chapters, cannot move a chapter across files and
  leaves unclear whether excluding one removes its audio or only its mark. To remove
  only the mark, the previous chapter is extended over it.
- What counts as one book follows the CLI: complete disc sets, a single generic folder
  such as `MP3`, and M4B files named as parts. Anything else is an error that the user
  can override, never a silent merge.
- The series and its position are written as `series` and `series-part`, the tags that
  Audiobookshelf reads first. Only the first series.
- The full title is "Title: Subtitle" and the album is "Title", and the summary is also
  in the comment, as in the CLI.
- Six qualities, those of the CLI: original by default, and 64 mono, 96, 128, 192 and
  256 kbps stereo, never above the source. The app says that a higher one does not improve it.
- An existing file is only replaced when it is the same book, or with permission given for
  that exact path (see "When the file exists" for the settings). That permission ends
  when the name, the folder or the file changes, and after it is used. Undo can withdraw
  it but not give it back.
- Online results start selected only when their length matches the book, and only the
  fields the book lacks are ticked. Nothing is applied until the user does it, except for the
  automatic search of a new book when the match is certain (see below).
- The length of a result is the total of its chapters when the catalog has them. The
  length it gives apart was wrong, by up to eight hours, in 6 of 32 real books on 2026-12-28.
- Where the chapters come from is always visible and can be changed: file names, file
  tags, chapters in the files, a playlist (M3U, M3U8) or cue sheet, or the internet. Each
  source keeps the changes made to its own list, so switching never discards them, and
  every switch can be undone.
- A playlist or cue sheet in the folder is used without asking only when it is the only one
  that fits the audio exactly, it says something new and the files have no chapters of their
  own. "Exactly" means the same files, each once, with lengths within 3 s. Otherwise the app
  says what does not fit and offers it. Audio that a list omits goes at the end, included:
  leaving audio out is the user's decision.
- The entries of a list are only compared with the files already found in the book's folder.
  Nothing they name is opened, so they cannot lead outside it.
- Chapters from the internet: only the names when the number of chapters is the same; the
  catalog's own cuts when the number or the lengths differ and the total length is within
  1.5 s, allowing for a missing publisher's intro, outro or both. Checked with 20 real books on
  2026-12-27: the 15 within that tolerance had 57 of 60 sampled cuts in a silence, two within
  0.35 s and one 1.2 s away. Shown beside the current ones, and applied without asking only by
  the automatic search. It used to be never: with 32 real books most had a single chapter or
  numbers, and the user expected the names on adding them. It only happens when the match is
  certain, the current chapters say nothing (one, numbers) and the catalog's names do, under
  the same limits as by hand. The previous list stays in "Chapters from".
- The cuts of the catalog drift by up to 3.6 s, so each one is moved to the pause that the
  reader leaves before a chapter. Only the audio around each cut is decoded. A pause is
  relative to the recording: over 35 % of the way from its floor to its voice there is sound.
  The drift is a line over the number of the chapter, because each part gains or loses the same
  (it is not proportional to the time), and it is the one through the most seconds of pause, so
  a longer pause nearby does not win. The cut goes in the second half of the pause, half a second
  before the voice, which keeps breaths and soft consonants.
- When every cut is in a pause that agrees, there are four or more, no other pauses fit as well
  and the lengths differ by at most 10 s, a book with one chapter is divided without asking, even
  if the names are only numbers. No cut may lack its pause: none of the 235 of the nine books
  that needed it did. If one does, the limit of 1.5 s is back, and the cuts are offered with the
  nearest pause as a guess. A book with its own chapters keeps its cuts, unless the older rule
  of the same total length replaces them.
- Measured with nine books on 2026-12-28: 235 of 235 cuts in a pause, at most 1 s from the line,
  in 0.6 to 4 s for each book. Transcribed after each cut, every chapter starts with its title
  within 0.6 s, without words of the previous one.
- Books of the list completed before this existed are looked at once more, only their chapters,
  if they have one, were not edited and the automatic search is on.
- "Listen for the Names" proposes what the reader says at the beginning of each chapter. It is
  never applied without asking: the names go through a sheet, and those that are clear start
  chosen when the current one is only a number. The pause after the name is what says where it
  ends, compared with the other chapters of the same book, since the full stops of a transcript
  also separate a subtitle. A name keeps the number that is heard, which is the one in the
  book, and "Part 2" when the chapter opens it. Of 201 chapters in 11 books, 159 started chosen:
  141 were right and 18 needed a small correction. 36 were marked as not sure, mostly credits.
  "Select All" above the names ticks or unticks every one that has a name, also the not sure
  ones, so that names a book already has can be replaced in one go.
- Updates come from Sparkle, the only dependency, pinned to an exact version. Replacing an app
  that is running and checking who signed it is not something to write again. Each release on
  GitHub has its `appcast.xml`, with only that version, and the app reads the one of the latest.
  That leaves out betas, which would need another feed. Sparkle asks before looking by itself.
  The notes are `CHANGELOG.md`, which is inside the app for What's New. Checked by updating a
  sandboxed copy from a local feed.
- Search Online compares what the book has with what the catalog has, in the same order for
  the cover, the details and the chapters, and only offers what differs. The ASIN is a detail
  of its own: it used to be written with any other one, without saying so. The sheet takes
  most of the window, because the system opens it as narrow as it can be.
- The names that are heard can be written as in a table of contents: that of the EPUB in the
  folder of the book, of one with the same title and author in the EPUB folder of Settings, of
  a file, or pasted. What is heard says which chapter each name goes to, by its number and how
  it begins, always in order; the contents say how it is written. A subtitle that is read but
  is not in the contents is left out, and what is not in the contents, such as the credits,
  starts not chosen. If several EPUBs differ, the user chooses. EPUBs are only read. Checked
  with two real books: 22 of the 22 chapters that are in their contents.
- The list can be searched by any words of the title, people, series, identifiers or folder.
  What the search hides is never deleted with the keyboard.
- The files often begin with the credits as "Chapter 1", so everything is one number off. When
  the first chapter begins with credits, up to 3 minutes of it are listened to: it is called by
  the heading that comes after them ("Introduction", "Preface"), "Opening Credits" if there is
  none, or both if the heading is at its end, where a part is announced. Without a heading, one
  of more than 5 minutes is left as not sure. The last one can be "Closing Credits". Checked
  with ten real books, all right.
- The transcription is SpeechTranscriber, which only works on the Mac. There is no other way
  if it is not available, because SFSpeechRecognizer can send the audio to Apple. The model of a
  language is downloaded only when the user asks for it. The language comes from the catalog
  or from the description; if neither says, the user chooses it. In the sandbox it needs no permission, entitlement
  or usage text (checked in a Release build). During a conversion it runs at a lower priority: a
  book of 5 h 49 min took 61 s with it and without it.
- Someone the catalog lists with a role after a dash ("Ken Liu - translator") is not an
  author, unless there is nobody else.
- Closing the window does not quit. The list and its edits are saved on every change, one
  file per book, with security-scoped bookmarks to the folders. A book that moved is found
  again; one whose disk is missing waits for it with its edits; a damaged file is set aside
  and the other books stay. Quitting only warns when the list could not be saved.
- A book that is open in a sheet (search, names heard, chapters of a file, better cover) is not
  converted until the user finishes with it. A book cannot change once it starts, so what was
  chosen in the sheet would be lost. The batch waits, says so, and lets the Mac sleep meanwhile.
- Listening can go on with its sheet hidden, because an hour of audio is not something to wait for
  in front of a sheet. There is one session at a time; the ear in the toolbar shows it again.
- Commands of the window wait while a sheet is open (`AppState.hasSheet`), and open the window
  first when it is closed.
- Undoing the addition of books takes them out of the list. What a command did to several books is
  undone in all, and all of them are selected, so that nothing changes out of sight.
- After removing a book, the next one is chosen as the list shows it, by groups and with the
  search, and not in the order they were added.
- The finished file of a book in the list is not a new book when it is dropped on the window. It is
  usually the end of a drag that began there.
- Appearance has a setting of its own although macOS already has one, which Apple advises against.
  It is a preference of the user the app was made for.
- The accent colour has white text on it, so it keeps 4.5:1 in light and dark, with darker variants
  for Increase Contrast.
- The toolbar cannot be customized, because its buttons change with what is selected. That is why the
  View menu does not offer it.
- The window has the minimum width of the columns that are visible, instead of one for all.
- Several books can be selected, and a command acts on all of them. Joining makes one book
  in an order the user chooses, and can be undone.
- The identifier (ASIN) in a folder or file name is looked up first and never stays in the
  title. An identifier or an Audible link can be typed as the title.
- Where two covers are compared, each one says its source and its size, as in Calibre. The
  source is saved with the book. A cover changed before December 2026 may show none, because it
  was not kept, and a guess could be wrong.
- The size of the cover is always below it, with a notice under 1000 pixels. A better one is
  looked for in three places at once and shown next to the current one: a larger image can still
  be the wrong one, so the user decides. The largest is selected if it is larger than the
  current one. Settings says for each place whether it is asked for every new book, only when
  the user presses the button, or never. Audible starts with the first, the others with the
  second.
  - Audible, by ASIN: 2400 × 2400.
  - Apple Books, by title and author, with its public search: it had 30 of 32 real books on
    2026-12-29, most of them of 2400 or more, and they are taken at 3000 at most. Its first
    answer can be another book of the author, so the title and a surname have to match.
  - Libro.fm, by ISBN, which cannot be another book: 28 of 29, always 1120 × 1120.
  - Left out: Google Books refused the requests, Open Library had one of six and small, and
    OverDrive rejected the search.
- The panel shows the two identifiers that exist for audiobooks and that Audiobookshelf reads:
  ASIN and ISBN. Both can be edited, and go into the file. The ISBN is that of the audiobook,
  not of the printed book. Books completed before the app knew about it get it once; that is
  not a step of Undo, but Revert takes it away.
- A text file or the contents of an EPUB are one more source of chapters. An EPUB has no
  times, so it only gives names, and the user leaves out those that are not in the audio.
  EPUBs come from anywhere: they are read in one pass that stops at the first entity they
  declare, in an encoding that the app decides. Refused as well are entries above 4 MB or larger than declared, more
  than 10,000 names and more than 200 nested elements.
- A finished M4B is updated instead of copied, because what changes are its details, cover and
  chapters. Then it goes where every result goes, with the same naming, as Picard does when it
  saves: to the chosen folder, or to a new name in its own folder, where it gets no subfolders,
  which would nest with each update. The new file is complete before the old one is removed.
  The old one stays, and the app says so, when it cannot be removed or another app changed it
  meanwhile. Its folder is removed only if it is empty and has the name of the book: a folder
  with one book can also be the one where the user keeps them all. The audio is copied as it is and the tags the app does not know are kept. Until
  December 2026 it had to be asked for in each book; now a setting, or the book, can ask for a
  copy instead. The new file is checked before it takes the place of the old one. If another app
  changed the original since it was read, it is read again instead of being updated.
- The button says what will be done: "Convert" encodes or joins, "Update" changes a finished
  book, "Save a Copy" leaves it alone and "Process" is a mix of them, with how many of each in
  its help. Each ready book in the list says the same in words, without a symbol: in all of
  them it would hide the ones that need attention.
- Symbols are for actions, states and sources, never beside the name of a field. A symbol and
  its text are always 6 points apart (`ButtonLabelStyle`), and buttons in a column are equally
  wide. The main button of the toolbar has its own margins, because the toolbar does not centre
  a `Label` in a filled button.
- The toolbar shows Finder and Books for a finished book, and the searches for the others.
- The toolbar follows Apple's guidelines and the Mac apps in its awards of 2024 to 2026
  (Ulysses, OmniFocus, Essayist, Things): symbols without text in groups by what they are for,
  a single button with a name and colour, and the one of the details at the end. Symbols have
  one colour, and the others are left for warnings and results.
- Several genres are written joined with semicolons, although the CLI writes only the first:
  Audiobookshelf separates them (`parseGenresString`). A genre with a slash in its name makes
  it separate by slashes instead.
- Lookups that fail for a while are tried again after 1, 2 and 4 seconds, and answers are kept
  for seven days unless Settings says otherwise. Podcasts, which Audible mixes with the books, are left out.
- Interface: a workbench, built with standard macOS parts.
  Books in the translucent system sidebar, chapters in a table on the plain content
  background, and the book's fields in an inspector, all visible at once and without tabs.
  The inspector uses plain names and never those of the
  tags. The accent colour comes from the icon and gives way to the one chosen in System
  Settings.
- "Organize Library" follows the CLI's rules, with three differences: a folder of several
  books stays where it is (the CLI takes it apart), a name that is taken is skipped (the CLI
  adds a number), and the books in the list are not touched. The full list comes first, the
  moves can be undone until the app quits, and nothing is ever replaced.
- Settings is a window with a fixed sidebar and five panes (General, Files, Conversion,
  Chapters and Covers, Search Online).
- One setting turns on the notifications of what takes long: processing and listening for the
  names. They come only while another app is in front, and not for something that was stopped. Listening also says when it needs a language.
  macOS is asked for permission when a job starts or the setting is turned on, because at the
  end nobody would see the question. Settings says when macOS blocks them. A click opens the
  window.
- Each pane has a symbol in its own colour, only there. The search looks at the names and
  choices of the settings, and the one chosen is shown marked in its pane. A new setting has
  to be added to `Setting` to be found.
- A finished book is shown to be read: its details are text that can be copied, without empty
  fields, cover buttons, output or the source of its chapters. "Edit Again" is the only button
  of its message, because Finder and Books are in the toolbar.
- When the only ready book is not the selected one, the button of the toolbar keeps the number
  ("Convert 1"), so that it does not seem to be about the book in sight.
- Every setting starts at what the app did before it existed. A book that is being converted
  keeps the name, the folder and the format it started with.
- The name of the file is always in the inspector. Before the work it is what the result will
  be called, with the present name below when it changes. Afterwards it renames the file on the
  disk with Return, never over another one, and can be undone.
- The templates of the user are a list with an optional name, kept with the settings. Two never
  have the same pattern, because the pattern is what the settings and each book keep: changing
  or deleting a template never renames a book that already used it. The pattern that could be
  written before the list existed becomes its first template.
- A template can use every field of the inspector except the description. `{title}` is the
  short one and `{fulltitle}` the whole one. Of several genres, the first. A `/` makes folders,
  as in Picard, and then the Subfolders setting is not used.
- To rename a file, macOS asks for access to the folder that holds it. A file that was added
  alone waits in "To Review" until the user chooses that folder, once for all its books.
- File names come from a pattern of tokens. A value that is missing takes its separators and
  brackets with it, and a pattern without any value gives the title. Each value is cleaned on
  its own, by Unicode scalar: a combining mark after a slash hides it from a comparison by
  characters, but not from the disk. The final path is checked again to have exactly the
  expected folders below the destination; if not, the book is refused and nothing is written.
- Trailing dots are removed from names, which the first versions kept.
- M4A is the same file with another extension: the system's writer refuses chapters in
  `.m4a`, so it is written as `.m4b` and renamed. No MP3: macOS has no encoder for it.
- When the file exists: replace the same book, ask, skip, keep both with a number, or always
  replace. The first is the default. It is the same book with the same ASIN or, if either has
  none, with the same title, author and narrator, and always with a length within 2 %: two
  recordings of one title are different books, and half a book never replaces the whole one.
  When it is not certain, both are kept. Picard also numbers by default; no app that was looked
  at replaces by default. The settings never replace a file of another book of the list.
- Each new book is looked up when it is added, one at a time. It was off at first, since it
  sends titles out; the user expected the ASIN and the cover without asking, so it is on unless
  switched off, which drops what is pending.
- When the connection fails before the chapters or the cover arrive, nothing is taken: the
  book keeps waiting, and is looked up again when the connection or the app comes back.
- It completes a book without asking only when the match is certain: the ASIN in the files, or
  the same title (without subtitle, case, accents or punctuation) and a shared author; and in
  both cases the same length, to 1 % and at most 2 minutes. Without an author, the title and a
  chapter total within 1.5 s. With two equally certain, none: the user decides.
- Settings says apart what a new book gets by itself: details, chapters and the cover of each
  place. The chapters need the details, because they are the ones of the edition that was
  found; the search still reads them to compare the length. A cover does not: with the details
  on demand, a place is asked with what the files say (Audible needs an ASIN, Libro.fm an ISBN).
- Of several covers for a new book, the largest. Apple Books is then only asked with an author,
  because nobody looks at the answer. When a book is left for the user to review, its cover is
  too; when Audible finds nothing, the other places are still asked.
- It also replaces the cover of the files when the one of the catalog has more pixels, which
  Revert undoes. A cover that the user chose or removed stays.
- It fills what is empty or came from the name of the folder, the cover if there is none and
  the ASIN. The one exception is an artist that is the catalog's narrator while the folder
  names its author. What the user edited is never touched. The book says which edition it came
  from, and it can be reverted then or in another session, or undone as one step.
- `Author_One,_Author_Two_-_Title` in the name of a folder or file gives author and title when
  the tags do not. "A - B" with spaces can be either way round, so only the search tries it.
- MP3 chapters (ID3 `CHAP`) are read by the app: AVFoundation does not give them, cuts some
  covers in the wrong place and drops the whole tag of some files that have them.
- When a new version reads files better, the books in the list are read once more and looked
  up as new ones. Edited books keep their edits.
- Languages: the nine of the README, with the one chosen in the app kept where System Settings
  keeps it. It never changes what is written to the books nor the region of the search.
  `M4B` and `To_Convert` are not translated, because the CLI looks for them.
- Library folder: optional and only read. The app lists names and sizes when it opens and on
  request, and offers the books without a finished M4B in their folder, or beside it with the
  folder's name. Nothing is added or converted by itself. Whatever is not clear is offered.
- A converted or hidden book is recognised by the names and sizes of its files, all of them,
  so it can move. When two books of the library have the same ones, each only counts in its
  own place. The record is `Converted.json`, apart from the list, and outlives it.
- A book added from the library is never saved next to its original, because nothing is
  written there. It goes to the chosen folder, and that is the path shown.
- Even volume: one fixed gain for each source file, towards -18 LUFS (ITU-R BS.1770) without
  passing -1 dBTP, and no compressor, so nothing changes inside a file. -18 is between what
  Apple asks of podcasts (-16) and the range of Audible's ACX (-23 to -18 dB RMS, measured in
  another way). A louder target would leave more files short because of their peaks; those are
  named when the book finishes. Files under 3 s, silence and noise below -50 LUFS keep their
  level. macOS has no public API that measures loudness, so the app does it.
- Even volume needs encoding, so the setting for new books leaves out those whose audio would
  be copied. In these only the user turns it on, book by book.
- The Rust CLI continues as a separate, cross-platform open source project.

## What the CLI does and where it is in the app

Every row was run on 2026-12-27, and the two about pauses and heard names on 2026-12-28: its tests, and the app itself where the last column says so.
"Models" are the tests of `ForgeModelTests` and "engine" those of `ForgeEngineTests`.

| CLI | In the app | Tests | In the app itself |
|---|---|---|---|
| `build --root`, disc folders, natural order | Add Folders, or drop them | engine `ordersTracksNaturally`; models `convertsALibrary` | yes |
| `directories.source` | Settings, Files, Library folder: offers what is not converted | engine `LibraryScanTests`; models `offersAndAddsNothingByItself`, `remembersWhatWasConverted`, `aMissingDiskIsNotAnEmptyLibrary` | yes, except the folder panel |
| `build --out`, `directories.output` | Settings, Files: chosen folder, or next to the original | models `remembersTheSettings`, `aNewFolderIsForTheBooksThatHaveNotStarted`, `savesNextToTheOriginalWhereItCan`, `keepsAccessNextToTheOriginalAfterQuitting` | yes |
| `max_concurrent_files_per_book` | Settings, Conversion, Automatic by default | models `encodesAsManyFilesAsChosen` | shown |
| `build --parallel` | Settings, books converted at once | models `convertsAsManyAtOnceAsChosen` | yes |
| `build --skip-existing`, `--force` | Settings, Files: same book, ask, skip, keep both or replace; Replace Existing Files | models `replacesOnlyTheSameBook`, `skipsWhatIsAlreadyThere`, `keepsBothWithANumber`, `replacesOrSkipsExistingOnesAsAGroup`, `needsAnAnswerBeforeReplacing` | yes |
| `build --merge-m4b` | Join as One Book | models `joinsInTheChosenOrderAndSeparates`; engine `joinsFinishedBooks` | yes |
| `build --quality` | Quality, in the book and in Settings | engine `encodesAtTheFixedLevels` | yes, 64 kbps mono |
| `build --chapter-source`, playlists and cue sheets | Chapters from | engine `usesTheOnlyOneThatFits`, `dividesALongFile`; models `takesAListChosenByHand` | yes |
| (not in the CLI) | Listen for the Names | engine `HeardTitleTests`, `HeardOpeningTests`; models `ListeningTests` | yes |
| (not in the CLI) | Names as in the contents of an EPUB | engine `HeardContentsTests`, `findsTheEPUBOfABook`; models `writesTheNamesAsInTheContents`, `asksWhichEditionWhenTheyDiffer` | yes |
| (not in the CLI) | Find a Book | models `findsBooksByWhatIsTyped` | yes |
| (not in the CLI) | Cuts at the pauses | engine `SilenceTests`; models `dividesTheBooksCompletedBeforeOnce` | yes |
| `chapter_source` | Settings, Chapters and Covers | models `beginsWithThePreferredChapters` | shown |
| `audible.enabled`, `auto_match` | Settings, Search Online: completes only when certain | models `CompletionTests`, `searchesNewBooksOnlyWhenAsked`, `nothingIsAskedOnceTheSearchIsOff` | shown |
| `audible.region`, `download_covers`, `cache_duration_hours` | Settings, Search Online | models `NewCoverTests`, `keepsWhatTheOldCoverSwitchSaid`, `keepsNoAnswersWhenAskedNotTo` | shown |
| `build --fetch-audible`, `--audible-auto-match` | Search Online with several books, confirmed one by one | models `searchesOneAfterAnotherAndWaitsForEachAnswer` | yes |
| `metadata fetch`, `--asin`, `--title`, `--author`, `--region` | Search Online | engine `readsABook`, `searchesAndSendsNothingElse`; models `looksForTheIdentifierFirst` | yes |
| `metadata enrich`, `match` | Open the M4B, search, Update | engine `changesAFinishedBookWithoutTouchingItsAudioOrOtherTags`; models `updatesAFinishedBookUnlessACopyIsWanted` | yes |
| `match --keep-cover` | Untick the cover | engine `appliesOnlyTheChosenFields`; models `appliesOnlyWhatWasChosen` | ticks shown |
| ASIN in names, `--auto-detect` | Looked up first, and removed from the title | engine `findsItInNames`, `comesFromTheFolderAndStaysOutOfTheTitle` | yes |
| `enrich --chapters`, `--merge-strategy` | Chapters from, From a File: names, or names and times | engine `readsTheThreeFormats`, `fitsNamesAndTimes`, `readsTheContentsOfAnEPUB3`; models `importsChaptersFromAText` | yes |
| `enrich --chapters-asin` | Search Online, Chapters | engine `cutsOneFileAtTheTimesOfTheCatalogue`, `allowsForAMissingIntroAndOutro` | yes |
| Cover names, embedded covers | Settings, Chapters and Covers | engine `looksForTheCoversTheUserNames` | shown |
| Retries and cache | Automatic; Settings, Saved results | engine `triesAgainWithLongerWaits`, `keepsAnswersForAWeek` | size shown |
| Log files | Save Report | models `reportsWhatHappened` | no, it opens a save panel |
| `organize`, `--dry-run` | File, Organize Library | engine `OrganizerTests`; models `organizesWithUndoAndLeavesTheListAlone` | yes, except the folder panel |

File name templates (models `MovingTests`), subfolders, M4A, even volume, appearance and language exist only in the app.

Settings of the CLI that are left out, and why:

| Setting | Reason |
|---|---|
| `enable_parallel_encoding` | One file at once per book does the same |
| `max_concurrent_encodes` | It only lowers the number of books at once, which has its own setting |
| `max_retries`, `retry_delay` | A conversion fails here for reasons that repeat; Try Again is in the book |
| `keep_temp_files`, `temp_directory` | Drafts are always removed |
| `rate_limit_per_minute`, `api_max_retries` and its delays | Fixed and low, so nobody can overload the service |
| `m4b_folder`, `convert_folder` | The same names as the CLI, so that both understand the library |
| `log_to_file`, `log_file`, `log_level` | Save Report |
| `aac_encoder`, `use_apple_silicon_encoder`, `ffmpeg_path`, `atomic_parsley_path` | The engine is Apple's and uses neither tool |
| `fetch_chapters`, `match_mode`, `default_language`, `default_bitrate`, `default_sample_rate`, `prefer_stereo`, `encoding_preset`, `force_reprocess`, `normalize_existing` | They have no effect in the CLI |
| `config` commands | There is a Settings window |

## Not proven yet

- Old, imperfect MP3 rips from the wild. Tested with generated files and with real books
  split into MP3.
- Macs with an Intel processor. The app is built for them, but nobody has tried it.
