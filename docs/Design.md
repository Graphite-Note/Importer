<!--
File: Design.md
---------------
Layer: Documentation
Description: How the Importer is built: its layers, what the host provides, how it reaches Graphite (linked first,
             a downloadable WebAssembly plugin later), how Notion is read and what it does better than Obsidian's
             Importer, how the other apps' exports and Airtable's API are read, what each keeps and loses, and what is
             uncertain.

Authors: Bahey Shalash
Version: 0.15
Date: 23/12/2026
-->

# Design

Decided 2026-11-26: the importers are written in Swift in this repository instead of forking Obsidian's JavaScript Importer. Notion first, the other formats after. Graphite links the package first and later loads it as a downloadable plugin compiled to WebAssembly.

## Aims

1. **Ordinary files.** An import is a folder of Markdown notes, `.base` files and attachments that Obsidian and Graphite read alike. Nothing needs the importer afterwards.
2. **Nothing lost in silence.** Every page and database ends in the import report, a note in the import's folder that says what was converted, what was simplified (a block's color dropped, a synced block copied, a formula function Bases lacks) and what was left out, with a link to each note.
3. **Bounded memory.** An export of several GB is read entry by entry from the picked file, never loaded whole. Attachments are copied in pieces.
4. **Never overwrite.** A destination refuses to replace a file. Importing again updates only notes the importer wrote and nobody edited since.
5. **One code base everywhere.** The importers use the Swift standard library alone (since 0.2.0: no Foundation, no Apple frameworks, no Dispatch), within what Embedded Swift compiles, so the same code runs in the Mac and iPad apps, in tests on Linux, and as a WebAssembly plugin of under a megabyte. Only `ImporterFileSystem`, which reads and writes files on disk for the hosts that link the package, uses Foundation.

## Layers

| Target | Holds |
| --- | --- |
| `ImporterCore` | Vault file names (`VaultFileName`), the names taken in a folder (`VaultFolderNames`), vault paths (`VaultPath`), the destination (`ImportDestination`). The source read by range (`RandomAccessSource`), zip archives with zip64 (`ZipArchive`), a DEFLATE decoder (`Inflater`) and CRC-32, the files of an export across its parts and nested zips (`ExportFileTree`), temporary storage for compressed nested zips (`TemporaryStorage`). An HTML reader (`HTMLDocument`), CSV tables (`CSVTable`). The model of a note (`MarkdownBlock`, `MarkdownInline`) and its writer (`MarkdownWriter`), front matter and property types (`FrontMatter`, `PropertyType`), bases (`BaseFile`), the import report (`ImportReport`). The text functions the importers took from Foundation, written for the standard library (`TextFunctions`: trimming, replacing, splitting and finding text scalar by scalar, percent escapes, web addresses), each tested against Foundation's. |
| `NotionImport` | Notion's export names (`NotionExportEntryName`), the HTML export (`NotionHTMLImporter`, `NotionVaultPlan`, `NotionPageReader`, `NotionPropertyReader`, `NotionDateParser`). Notion's API (`NotionAPIClient`, `NotionAPIImporter`, `NotionAPIPageReader`, `NotionAPIPropertyReader`, `NotionAPIBaseWriter`), its formulas and rollups in Bases' formula language (`NotionFormulaConverter`, `NotionRollupConverter`). |
| `NoteAppImport` | The other note apps' exports. One importer a format (`EvernoteImporter`, `TextBundleImporter`, `KeepImporter`, `RoamImporter`, `LogseqImporter`, `PlainFilesImporter`, `TomboyImporter`, `AppleJournalImporter`), what they share (`ImportSession`: names, links, writes and report; `HTMLContentReader`; `MarkdownRewriter`; `OutlineWriter`), and `AppImporter`, which recognises whose an export is and hands it to its importer, Notion's among them. Airtable's Web API (`AirtableAPIClient`, `AirtableSchema`, `AirtableCellReader`, `AirtableBaseWriter`, `AirtableAPIImporter`). |
| `ImporterFileSystem` | Files on disk, with Foundation: a file read by range (`FileRandomAccessSource`), a vault folder (`FolderImportDestination`), temporary files in a folder (`FolderTemporaryStorage`), an unpacked export (`ExportFileTree.reading(folder:)`). For the hosts that link the package, the command and the tests. |
| `ImporterCommand` | The `importer` command, for manual runs: imports into a folder on disk. |
| `Plugin/` (a package of its own) | `ImporterWasm`, the WebAssembly module's exports and host calls, and the JavaScript plugin around it. |

A format reads its source into a small model of pages, blocks, properties and databases, then one writer per output kind turns that model into files. Formats share the writers, so Markdown, links and bases are written the same way whatever the source.

## What the host provides

The importer opens no file and sends no request on its own. The host passes:

- **The source** to read: random access to the picked export (read a range of bytes, the size), so a zip's central directory is read first and each entry is inflated as it is converted.
- **The destination** (`ImportDestination`): make a folder, write a new file, list a folder. Graphite writes through its coordinated vault writes, so iCloud and the index see each file once. `FolderImportDestination` writes a folder on disk, for tests and tools. The plugin writes through the plugin API (`vault.createBinary`, which refuses an existing file).
- **The transport**, for API imports: send a request, receive the answer. Graphite uses `URLSession` with the token from the Keychain. The WebAssembly build passes requests to the plugin runtime's `requestUrl`.
- **Temporary storage** (`TemporaryStorage`), for the few bytes that must be read again by range: a `Part-N` zip compressed inside the download is inflated there before its central directory is read. A zip stored inside another is read where it lies.
- **Progress and cancellation**: the importer reports pages done and pages left, and stops at the next page when its task is cancelled, leaving a usable partial import and its report.

## Reaching Graphite

1. **Linked.** Graphite depends on this package with an exact version, as it depends on MermaidDiagrams. Import › From Notion… opens a native sheet. Nothing of the importer is made until that sheet opens, so it costs nothing at launch or at rest.
2. **Downloadable.** Apple's guideline 2.5.2 refuses downloaded native code on iOS, but code run by WebKit is allowed, and Graphite's community-plugin runtime is a WKWebView. The package compiled to WebAssembly with the Swift SDK for WebAssembly, plus a small JavaScript plugin around it, becomes a plugin installed from Graphite's plugin list. Once it works on the iPad and the Mac, Graphite drops the linked copy and the app shrinks by the importer's size.

   The module (`Plugin/`) is built with Embedded Swift for `wasm32-unknown-wasip1` as a WASI reactor: 890 KB, 347 KB gzip, 258 KB brotli, against 6.3 MB (1.9 MB gzip) with the whole standard library and 53.6 MB with Foundation (Graphite's section 7 spike). It is carried inside the plugin's `main.js`, as plugins are installed from `main.js` and `manifest.json` alone. Each read, write and request is one host call (`importer_host.call`) that JavaScript answers later through `importer_resume`, so the import's async Swift code waits on the web view without blocking it. The picked files are read by range with `Blob.slice`, compressed `Part-N` zips are inflated into blobs the web view may keep on disk, and the vault is written through the plugin API. A file of up to 16 MB is written whole when its last piece arrives. A larger one is added in pieces of 16 MB with `adapter.appendBinary` to a hidden file beside it (`.week-1.mp4.notion-import-part-3`), renamed to its place once complete, and removed if the import ends first, so no write exceeds what a host accepts in one message (64 MB in Graphite) and nothing half written takes a file's name. An app whose adapter has no `appendBinary` gets every file whole.

## Notion

### From the HTML export

Notion's export is a zip (a zip of `Part-N` zips for large workspaces), everything inside a folder `Export-<identifier>` that the import leaves out. Each page is `<title> <identifier>.html`, its subpages in a folder of the same name, each database's rows in the folder of its page, with a `.csv` and an `_all.csv`. Exports whose files were renamed without identifiers are read too: a page is then known by the identifier in its `article` element and linked to by its path.

The import reads every page twice. The first pass keeps each page's whole title (the file name holds a shortened copy), whether it is a database, its headings, and the dates of its properties (to tell day-first from month-first dates). The vault places are then claimed, folder by folder, against the names already in the vault: a page's note and the folder of its subpages share one name (`Week 1.md` and `Week 1/`), a second page of the same title gets `Week 1 2`. Only then is each page converted and written, so every link resolves by page identifier, whatever its file was called. A link names the note alone when no other file of the import has its name, else its vault path. A note whose name is not its page's whole title (a colon or a slash a file name cannot hold, a long title cut, a number telling two pages of one title apart) keeps the title as its `title` property and an alias, and a base whose rows hold such a title shows its rows by it, a link to each note (`file.asLink(if(note.title, note.title, file.basename))`), as does a base over a folder it shares with other pages.

- Pages become notes, their icon as the `icon` property and their cover as `banner` (a link to the copied picture, or its web address), their description as the first paragraph. `banner` is the property Graphite draws a cover from, and the one the Banners and Pixel Banner plugins read in Obsidian. Obsidian's Importer writes `cover`, which neither draws.
- Blocks: headings, paragraphs, lists, to-dos, quotes, code with its language in the highlighter's name, equations as `$…$` and `$$…$$`, simple tables, dividers, images and files (embedded when in the export), bookmarks and embeds as links, links to pages as wiki links, the table of contents nested by level. A callout's title line holds its icon alone (one of Notion's own icon pictures as the emoji that draws the same sign, `‼️`) and its text is its body, plain, as Notion draws a callout, which has no title. One without an emoji is `[!info|no-title]`, which Graphite draws without a title row (a bare `[!info]` shows "Info"), and Obsidian ignores the metadata. Its type is taken from the icon (`[!tip]` for a light bulb, `[!warning]` for a warning sign, `[!info]` for Notion's info icon, `[!note]` otherwise). Toggles become folded callouts. Toggle headings stay headings: headings fold in Obsidian and Graphite, and the links to them keep working. Columns are a `> [!multi-column]` callout, each column a `> > [!blank]` callout of its blocks, as the Modular CSS Layout snippet that Graphite draws reads them, a column wider than the narrowest `[!blank|wide-2]` to `wide-5` by its share of Notion's ratio. Links to pages right after one another are the lines of one block, a compact list as Notion draws them. An empty paragraph between two keeps them apart, the gap Notion shows. A heading is bold already, so bold inside it is left out. A numbered list inside an item that starts at another number than 1 has an empty line before it, as such a list cannot interrupt the item's text. Synced blocks reach the HTML export as ordinary blocks, so they are copied without a mark to report.
- A text color is kept in the Colors plugin's syntax, `~={#e05a52}…=~`, plain text that Graphite reads and its Color menu writes, and Obsidian draws with that plugin: every Notion text color, gray and brown included, by its hex between Notion's light and dark tones, so that it reads in both themes. A color ends with its block, so one spanning blocks is written in each, and never stands inside code or math, where no color marker is read: their color is left off and reported. Text that would read as a marker (`=~`, `~={`) is escaped. The yellow background is a highlight, `==…==`. Another background is `<mark style="background:…">`, the one form left in HTML, as Markdown and Graphite have no colored highlight of their own yet. Notion's default background is none. A paragraph's, heading's or list item's color colors its text the same way. A callout's background is its type (`[!danger]` for red, `[!warning]` for orange and yellow, `[!success]`, `[!info]`, `[!example]`), else its icon decides. Other blocks' colors are dropped and counted in the report. A picture keeps the width Notion shows it at, `![[x.png|720]]`. Before 2025 Notion's export wrote a line break before a change of style right after a line break, which is dropped. Since 2025 (its blocks carry `dir`) every line break is one. A date mention is its date, without Notion's `@`.
- Text is written so that it reads as Notion shows it. Spaces at the edges of a style or a link's label go outside it, so that the words beside it stay apart. Where a style's delimiters cannot open or close in place by CommonMark's flanking rules (`**Impact :**Interruption`, punctuation at an edge with a letter beside it), the style is written as its HTML element (`<strong>Impact :</strong>Interruption`), which keeps every character in its style. Code spans next to each other are one span (two would read as one run of backticks), and bold or italic over a whole code span is written around it (`` **`x`** ``). A link whose text is a space is a linked space (`[ ](…)`), one without text shows nothing (`[](…)`), as in Notion. A link's label escapes its own brackets (`[\[3\]](…)`, not a wiki link). A bare address is written bare only where an autolink reads it whole, else between `<` and `>`. `$` is escaped only on a line where two could pair into math, `#` only where it starts a tag (after a space, not inside an address). A rule opening a note is `***`, as `---` there would open its properties. A list item without text keeps its place, its marker alone.
- A picture or file held inside the page (a `data:` address) is written beside the note and embedded. A picture the export lacks is marked in its place, `_(picture not in the export: name)_`, and reported. A wiki link's text holds no style: a style over its whole text is written around the link (`_[[Brakes]]_`), the spaces at its edges beside it, and losing a code style there is reported. A link to a heading names it as the note writes it (its math as `$…$`, its color), as Obsidian and Graphite match a link against a heading's written text, lowercase and with `:`, `$`, `\` and the like read as spaces. A block inside inline content (a toggle heading's `h2` in its `summary`) keeps its styles and math.
- A database's page becomes a base: a table view, named after the database as Notion shows its title above the table (the export names no view), of the columns its page shows, in their order (the title, the note's name, where Notion shows it) and at their widths, over the folder its rows are in (`file.folder`), whatever the page's file is called. A view of a database on another page is a base in that page (a `base` code block) over the database's rows: the view's columns in order and at their widths, and, when it shows some rows only, those rows (`file.path`), reported, as the export does not give the view's filter. A view whose table the export gives without a row shows none in Notion (a filter matching none, a tab of the database's views, a board of empty columns, while a timeline exports its rows even outside its window), the database's own view in its page too: a base of the database's rows under the view's name, whose filter matches no note, reported. The database's own base keeps every row. A property shown without a name is named `Untitled`, as Notion calls what has no name, reported once. A database whose rows the export lacks (they link to notion.so) is a note with its table as a Markdown table, reported. Each row is a note whose properties are typed from Notion's `property-row-*` classes: text, number, check box, date or date and time, lists, links to pages (relations) and attachments (files), `Tags` as tags. The types join the vault's `.obsidian/types.json` through the destination, which keeps every type already there and says which. A row the database's CSV holds without a page in the export becomes a note of its properties. An inline database is embedded where the page had it (`![[Tasks.base]]`).
- Attachments are copied next to the pages that hold them, piece by piece, their names decoded when Notion left percent escapes in them.
- A Markdown export is refused with a message saying to export again as HTML.
- Notion's export since 2025 is read the same: icons in `data-emoji` with no text (also the article's `data-notion-page-icon`), callouts as `<aside>`, a database's table inside `collection-content-wrapper` with its column widths in a `colgroup` (the base view's `columnSize`) and its columns' types named by their icons' pictures, subpages in a folder named after the page's title without its identifier, the database's CSV beside its page.
- A phone number or an e-mail address that Notion links as written is a `tel:` or `mailto:` link, not a missing page. A zip inside a page's folder is a file the page holds, copied as it is; only zips at the top of the export are its `Part-N` parts.
- A page the export holds twice (a backup folder beside the original) is imported once: the copy the other pages link to, the other copies reported.
- A number Notion shows formatted is a number: `15%` as 0.15 (Notion keeps the fraction), `£42,000.00` as 42000, with the format reported. One that cannot be read is text, typed as text.
- Files are named as the vault paths spell them, composed (`Café`), where Foundation's file addresses would decompose them on Apple's systems.

The import report lists every note, base and attachment written, and what was simplified, left out (with the entries refused because their path or link could reach outside the export) or failed, with a link to each note.

### From the API

An internal integration's token (`ntn_…`), kept by the host (the Keychain in Graphite), never seen by the importer: the host's transport adds it to requests marked for Notion's API, and never to a file's address. Requests keep to Notion's limit of 3 a second after a burst of 10, wait as long as a 429's `Retry-After` says, and wait longer each time on a 5xx or a lost network, for up to 15 minutes before giving up (`NotionAPIClient`, Notion-Version `2025-09-03`, with data sources). Its JSON is read by `JSONValue`, standard library only.

- Discovery: `POST /v1/search` lists the pages and data sources shared with the integration, `GET /v1/databases/{id}` each database. Pages nest as in Notion, a page inside a block going up to the page that holds the block. A chosen page or database takes everything inside it.
- Pages (`NotionAPIPageReader`): blocks read page by page with their children into the same Markdown model as the HTML export, so notes are written the same way: rich text with its marks, links and mentions, lists and to-dos, toggles as folded callouts, toggle headings as headings, callouts by icon, code, math, tables, bookmarks, files, child pages and databases as links and embeds, synced blocks copied, columns flattened, a table of contents from the page's headings, AI meeting notes with their summary, notes and transcript. Each note has `notion-id`, its emoji icon as `icon` and its cover as `banner`: a cover from the web as its address, one uploaded to Notion downloaded beside the note and linked.
- Databases (`NotionAPIBaseWriter`): one base per database over its rows' folder, with the first data source's properties. Table, board, gallery and list views become table, Kanban, cards and list views, with the properties each shows, a board's groups and their order, sorts, covers, and filters of one property each. Calendar, timeline and chart views become table views, reported. Formulas Bases can compute become the base's formulas (`NotionFormulaConverter`, its function table after Obsidian Importer's `formula-converter.ts`). Rollups become formulas over the notes their relation links to (`NotionRollupConverter`: counts, sums, averages, medians, extremes, ranges, unique values, checked shares), reading the related data source's properties to know its title and its tags. The formulas and rollups Bases cannot compute are written as their values and reported.
- Linked databases (a database showing another's data source, which the search does not list and a page's block names): no base of their own. Their views are added to the base of the database they show, each named after the linked database too (`Board (This week)`), and the page embeds that base on its first such view (`![[Tasks.base#Board (This week)]]`). Pages are written before databases so that every linked view is known when a base is written. A database Notion refuses to give is reported and its embed kept as its title.
- Rows (`NotionAPIPropertyReader`): the HTML import's types, relations as links inside the import and as titles outside it. A note whose name is not its page's whole title keeps the title as its `title` and an alias, and a base whose rows hold one shows them by it, as in the HTML import. A base with no view the integration can read gets one named after the database.
- Files Notion holds are downloaded while their page is written, as their addresses expire after about an hour, into the page's folder, in ranges of 8 MB written piece by piece.
- A revoked token or Notion unreachable ends the import with what was written and a report that says why. A page unshared during the import is reported and the rest imported.

- Importing again (`NotionAPIImporter.updateImport`, into a destination that is also an `UpdatingImportDestination`): every import leaves `.notion-import.json` in its folder, each note's and base's path with the fingerprint of the bytes written (`ContentFingerprint`, 64-bit FNV-1a). An update finds the earlier notes by their `notion-id`, wherever they were moved in the folder, and writes each page and database where the earlier import put it. A file still holding what the earlier import wrote is replaced, the host checking it is still the same at that moment. A file changed in the vault since, or one whose fingerprint is not known, is kept and reported. New pages and databases are added beside, and a file already downloaded under its name is kept, so nothing is written twice.

### Better than Obsidian's Importer

| Obsidian Importer 3.2.0 | Here |
| --- | --- |
| HTML export: databases become plain pages | Databases become bases with typed properties |
| API: only table views and boards | Table, gallery, list and board views as Bases table, cards, list and Kanban views, with their filters, sorts and groups where Bases can express them. Calendar, timeline and chart views reported |
| Linked database views skipped | A view of another database becomes a view in that database's base, embedded where the page had it |
| Log shown only in the modal | The import report, a note kept in the vault |
| Callouts, toggles and equations partly kept | Callouts with their icons as Obsidian callouts, toggles and toggle headings as folded callouts, math as `$…$` and `$$…$$`, code blocks with their language |
| JavaScript in a web view on iOS | Native code in the app, then WebAssembly in the plugin runtime |

Each row is a plan until the import of the test workspace shows it.

## The other note apps

All are in one module, `NoteAppImport`, not a module each: they share most of their code (names, links, HTML, outlines, the report), each is a few hundred lines, and one entry point has to know them all to tell them apart. A host that wants Notion alone still links `NotionImport` by itself, as the plugin does.

`AppImporter.recognise` tells the format from the names of the files, and from the first bytes of at most twelve of them where two formats share an extension (`.json`: Google Keep and Roam; `.html`: Notion and plain pages; `.note`). `AppImporter.importExport` imports with the format recognised or with the one named. The files a person picks go through `ExportFileTree.reading(picked:)`: it opens zips by their first bytes whatever their name, takes any other file as it is, and reads folders, a `.textbundle` among them, which is a folder shown as one file.

Every importer first claims a place for each note and file, then converts and writes, so a link is written knowing its target. A link names a file alone, or its vault path when two files of the import share the name. Notes in an app's trash are left out and reported, unless the host asks for them. Times are written in the person's time zone when the host gives it, else in UTC, which the report says.

| Format | Kept | Changed or left out, and reported |
| --- | --- | --- |
| Evernote (`.enex`, a folder a notebook) | Headings, styles, colors, highlights, lists, check boxes, tasks with due date, flag and reminders, tables, code, files (decoded in pieces, matched by MD5), tags, dates, author, place, source address, reminders. Links between notes, by the title they show | Encrypted text. A link whose text is no note's title keeps opening Evernote. Merged cells. The app a note came from |
| TextBundle, TextPack, Bear (`.bear2bk`) | The Markdown as written; Bear's tags of several words, highlights, underline, picture widths, links to notes and headings; dates, pinned, archived (a folder `Archive`), files | Encrypted notes. Files the text does not show go at its end |
| Google Keep (Takeout) | Text, bold and italic where the export has them, lists with check marks, labels, color, pinned, archived, times, files, link previews | The people a note is shared with |
| Roam Research (JSON) | Blocks as nested lists, headings, tasks, references and embeds as links to block identifiers, tables, attributes at a page's start as properties, days as `Daily notes/2024-03-05` | Queries and other components, kept as code. Files stay on Roam's servers. Pages without content get no note |
| Logseq (its folder) | The same, with tasks' priorities, scheduled and due days and repeats in the Tasks plugin's signs, page properties, aliases, namespaces as folders, assets with their widths, `#+BEGIN` blocks as quotes, callouts and code | Queries and macros, kept as code. Clocked times, display properties, whiteboards, Org pages, settings. DOING, NOW and WAITING are open tasks with that word |
| Markdown folders | Everything as written. A link is rewritten only where a name made safe, or the import's folder, would break it | Folders that start with a dot |
| HTML files | The page's content, title, author, description, keywords, address, files beside it and pictures inside it | Scripts, styles, forms |
| CSV | A base over a folder of notes, a note a row. Numbers, check boxes, dates and tags are told from a column's values, a column `content`, `body`, `text` or `markdown` is the notes' text | Dates that may be day/month or month/day stay text |
| Tomboy and Gnote (`.note`) | Styles, sizes as headings, lists, links, notebooks as folders, tags, dates | Small text, templates, the Backup folder |
| Apple Journal | Text, day, title, pictures, films, recordings | The files with details of suggestions |
| Samsung Notes (`.sdocx`) | Nothing: refused with what to export instead, as the format is not published | |

### Airtable

Airtable exports a table as CSV without its links, files and views, so a base is read through its Web API, as Notion's workspace is through Notion's. It lives in `NoteAppImport` because it shares that module's names, links, properties and report. The headers, the answers and the clock are Notion's own types under other names, so a host writes them once. The transport is a protocol of its own (`AirtableTransport`): a request says that it goes to Airtable (`isAirtableAPI`), and so a host cannot give Airtable's requests Notion's token.

- Requests: `GET` alone, at most five a second, evenly apart, as a second with one too many costs a wait of thirty. A 429 waits as long as `Retry-After` says, else thirty seconds. A 5xx or a lost network waits longer each time, up to 15 minutes in all. A file whose server keeps refusing it is given up after two minutes and reported. A 429 for the month's calls (1,000 a month in a free workspace) ends the import, as no wait helps.
- Order: the bases (`meta/bases`), their tables, fields and views (`meta/bases/{base}/tables`), then the titles of every record (a page of 100 at a time, the primary field alone), for which the notes' places are taken. Only then are the records read whole and written, page by page. Reading them twice costs one more request for each 100 records. It keeps the memory to one page and the titles, lets every link be written knowing its target, and gives the files' addresses, which Airtable lets expire after two hours, when they are needed. An address that is refused is asked for again with its record. When Airtable drops its place in a list, the list is read from its start again and the records already written are passed over.
- Places: `Airtable/<base>/<table>.base` over the notes in `Airtable/<base>/<table>/`, files in `Attachments` inside that folder, so that the base, which shows its folder's own files, does not list them. Each note has its record's identifier as `airtable-id`. A title no file can be named, or that two records share, stays whole as `title` and an alias, and the base shows it, as in Notion's import.

| Field | Property |
| --- | --- |
| Primary field | The note's name. A number, a date or a check box is a property too, to sort and count by |
| Single line text, email, phone, URL, single select, sync source | Text |
| Long text with formatting | The note's text when it is the table's only one, its check boxes as tasks, else text with its Markdown as written |
| Long text without | The note's text when it is the table's only long text, else text |
| Number, currency, percent, rating, autonumber, count, duration | Number. The currency's symbol is left out, 50% is 0.5, a duration is its seconds: each reported |
| Checkbox | Check box, `false` where Airtable gives nothing |
| Date; date and time, created time, last modified time | Date; date and time, in the person's time zone when the host gives it. A time zone set for the field is reported |
| Multiple select | List, or the note's tags when the field is called Tags |
| User, created by, last modified by; several users | The person's name, else e-mail address, as text; list |
| Link to another record | List of wiki links to the records' notes |
| Attachment | List of links to the files, downloaded in ranges of 8 MB |
| Formula, rollup | Their result, in the type Airtable gives it, reported as a value that no longer follows the others. An error or an infinite number is left out and reported |
| Lookup | List of the values, records and files among them as links |
| Barcode; button; AI text | The code's text; the address it opens; the text last generated |
| A type not known | Its value as its form says, reported |

A field called `title`, `aliases`, `tags`, `cssclasses` or the like, which mean something else in a vault, is written as `Title (field)` and shown by its own name. A grid is a table view of the fields it shows, a gallery cards, a kanban a Kanban view, and a calendar, a timeline and a Gantt view a table, reported. Of a view the API gives the name, the type and a grid's fields. Its filters, sorts, groups, colors and widths are not given, so every view shows every record. A gallery's pictures and a kanban's columns are not given either: the first field with attachments and the first single select stand in, reported by name.

Left out and reported: forms, comments (counted), the descriptions of tables and fields. Interfaces, automations, extensions and the history of changes are not in the API. Importing again writes a second copy beside the first.

### What is uncertain

Only some of these formats are documented by their makers. Each reader takes what it knows and leaves an unknown part out with a report, and these details rest on what exports show, not on a published description:

- Evernote: the `task` elements and the `--en-…` styles (`--en-codeblock`, `--en-task-group`, `--en-todo`, `--en-highlight`, `--en-syntaxLanguage`).
- Bear: the keys under `net.shinyfrog.bear` and the form of their dates, `::highlight::` and the colored circles in `==🟢highlight==`, `~underline~`, the comment with a picture's width.
- Google Keep: every key; Google publishes none.
- Roam: the whole file; the key of a numbered view (`view-type`) above all.
- Logseq: how a page's properties and an order list are written, which its documentation shows by example.
- Tomboy: the elements inside a note's text.
- Airtable: nothing has been read from a real base. The documentation does not give the forms of a formula's failed result (`{"error": …}`, `{"specialValue": …}`), of a mention (`<airtable:mention id="…">`) and a check box (`[x]` without a list marker) in a rich text, of a lookup of links or files, or of the answer when the month's calls are used up. They are read as clients and forum posts show them. How an array is written in a query (`fields[]=`, `recordMetadata[]=`, but `include=`) follows pyAirtable, a widely used client. Whether a grid's `visibleFieldIds` are in the order of its columns is assumed.
- Apple Journal: the classes of the pages (`pageHeader`, `title`), and the names of the files. A header is read as a date in English alone; in another language it stays in the text, and the date comes from the file's name.

### Damaged and hostile exports

A file that is cut short gives the notes before the cut and a report of it. Text that is no UTF-8 is read as UTF-16 by its byte order mark, else as Windows-1252, which the report says. Titles and names go through `VaultFileName` and `VaultPath`, so none leads outside the import's folder. Nesting is limited where a reader calls itself (72 elements of HTML, 100 blocks of an outline): what is deeper is kept at that depth, or, in Roam's JSON, its page is reported and the others imported.

## Tests

Swift Testing, on macOS and Linux, and a WebAssembly build of `ImporterCore` and `NotionImport` and of the plugin's module (Embedded Swift and the standard library), each module importing the test exports in Node with the result compared byte for byte with the `importer` command's, for every push. Each format is tested on material made for the purpose or published under a license that allows it, never on personal notes. Notion's HTML import is tested on Obsidian Importer's own test exports (`Tests/Fixtures/Notion`), compared file by file with an expected vault and line by line with upstream's expected notes, every difference explained, and on exports made by the tests for databases, CSV rows, nested parts, long titles, names already in the vault and paths that leave the export.

## Known limits

- The other apps' formats: reference links (`[text][name]`) and HTML inside a Markdown folder's notes are not rewritten when a name changes. A CSV table in a folder of Markdown notes or web pages is copied, not made a base. A page of Roam or a web page is held in memory whole, up to 128 MB and 64 MB. A heading block of Roam or Logseq becomes a heading, its blocks a list below it, and the blocks after it follow in the same list. Importing again writes new notes beside the earlier ones: only Notion's API import updates. Airtable's list of a view's records (`view=`) could give each view the records it shows, at a request for each 100 of them, and is not used.

- Embedded Swift has no weak references: there `HTMLNode.parent` is `unowned(unsafe)`, so a node must not outlive its document, which the importers never let happen. Embedded Swift also describes only the errors it is told of: a host's own error reaches the report as `ReportedError` with its words.
- Without `appendBinary` the plugin API writes a file whole, so the plugin holds an attachment in the web view's memory until its last piece, about twice its size at the write. With it, an attachment costs the web view about 16 MB at a time.
- Pages are read whole (refused over 256 MB each), attachments in 64 KB pieces. Real exports of 139 MB import in about 8 s with 160 MB of memory at most on a Mac.
- Importing the HTML export again writes beside the earlier import (`Course 2.md`), never over it. The API import updates an earlier import (above).
