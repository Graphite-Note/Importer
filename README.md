<!--
File: README.md
---------------
Layer: Documentation
Description: What the Importer is, what a Notion page looks like imported, its state, how to use it and where its plan
             lives.

Authors: Bahey Shalash
Version: 0.10
Date: 23/12/2026
-->

# Importer

Turns the exports of other note apps into an ordinary vault: Markdown notes, [Obsidian Bases](https://help.obsidian.md/bases) for databases, and attachments as files, so the result works the same in [Graphite](https://github.com/Graphite-Note/Graphite) and in Obsidian. Written in Swift with the standard library alone, and Foundation only for files on disk. It knows no app: the host gives it the export to read, the place to write and, for imports over the network, the way to send requests.

It reads Notion, from its HTML export and from its API, and the exports of Evernote, Bear and TextBundle, Google Keep, Roam Research, Logseq, Apple Journal and Tomboy, the library of Apple Notes on the Mac, the section files of Microsoft OneNote, and folders of Markdown, HTML and CSV files. Airtable it reads through its Web API. OneNote is read from its files alone, not through Microsoft's Graph API, which is how Obsidian's [Importer](https://github.com/obsidianmd/obsidian-importer) reads it.

## A Notion page, imported

Obsidian's Importer drops Notion's colors, writes a page's cover as `cover`, which neither Obsidian nor Graphite draws, and turns databases into plain pages. Here a page imports as Notion shows it: the cover and the icon (as `banner` and `icon`), columns, colored text and highlights (`~={#e05a52}…=~`, `==…==`), callouts with their icons, toggle headings that fold, equations, lists of links with each page's icon, and databases as [bases](https://help.obsidian.md/bases) with their columns in Notion's order and width, their rows by their whole titles, and their views on other pages filtered to the rows they show. The pictures show a course workspace made for the purpose, Notion on the left and the same notes in [Graphite](https://github.com/Graphite-Note/Graphite) on the right.

<p><img src="docs/pictures/notion-dark-1-top.jpg" width="49%" alt="A Notion page with a cover, an icon, a quote, a callout and three columns of links to pages"> <img src="docs/pictures/graphite-dark-1-top.jpg" width="49%" alt="The same page imported, in Graphite"></p>

The cover, the icon, the quote, the callout with its icon and the three columns of links, each link with its page's icon.

<p><img src="docs/pictures/notion-dark-2-database.jpg" width="49%" alt="A Notion database of assignments, then a red heading, folded headings and equations"> <img src="docs/pictures/graphite-dark-2-database.jpg" width="49%" alt="The database as a base, then the same headings and equations, in Graphite"></p>

The database as a base, a row's title with its colon kept ("Problem set 1: signals"), the red heading, the headings that fold, the equations and the highlight.

<p><img src="docs/pictures/notion-dark-3-checklist.jpg" width="49%" alt="A Notion checklist and a code block"> <img src="docs/pictures/graphite-dark-3-checklist.jpg" width="49%" alt="The same checklist and code block, in Graphite"></p>

A checklist and code with its language.

<p><img src="docs/pictures/notion-dark-4-linked-view.jpg" width="49%" alt="A Notion page showing a view of the assignments database filtered to two rows"> <img src="docs/pictures/graphite-dark-4-linked-view.jpg" width="49%" alt="The same view as a base in the page, its two rows, in Graphite"></p>

A view of the database on another page, a base in that page showing its two rows.

<p><img src="docs/pictures/graphite-light-2-database.jpg" width="74%" alt="The imported course page in Graphite's light appearance"></p>

The same notes in Graphite's light appearance: the colors are Notion's, chosen to read in both.

## State

Notion's HTML export and Notion's API import (version 0.9.0). A zip, several `Part-N` zips, a zip of zips or an unpacked folder is read entry by entry, never whole, with a DEFLATE decoder written in Swift. Pages become Markdown notes in the folders Notion nests them in, databases become [Obsidian Bases](https://help.obsidian.md/bases) over their rows, rows become notes with typed properties (added to `.obsidian/types.json`), attachments are copied in pieces next to their notes, links between pages are resolved by page identifier, and an import report note lists what was written, simplified and left out. Notion's Markdown & CSV export is refused with the reason.

Through Notion's API (since 0.3.0), with an internal integration's token that the host keeps and adds to its requests, the importer never seeing it: pages and blocks read page by page into the same notes, databases as bases with Notion's table, board, gallery and list views, their filters, sorts and groups, formulas and rollups converted to Bases formulas (with what Bases lacks reported), linked database views as views of the base they show, files Notion holds downloaded in ranges while their page is written, and Notion's limit of three requests a second kept, with waits on 429 and 5xx. Importing again into an earlier import's folder finds each note by its `notion-id`, replaces only what nobody edited since, and reports what it kept. A page's cover is its `banner` property, which Graphite and the Banners and Pixel Banner plugins draw.

The other note apps' exports (since 0.6.0) are read by `NoteAppImport`, one importer a format, each with its notes, files, tags, dates and links between notes, and an import report. `AppImporter` recognises whose an export is, so that an app can offer one "Import from Another App". What each keeps and loses, and which details rest on no published description, is in [docs/Design.md](docs/Design.md#the-other-note-apps). They have not been run on real exports yet.

| Export | File |
| --- | --- |
| Evernote | `.enex`, one or several notebooks |
| Bear, and apps writing TextBundles | `.bear2bk`, `.textbundle`, `.textpack` |
| Google Keep | the `.zip` of Google Takeout |
| Roam Research | the JSON export, `.zip` or `.json` |
| Logseq | the graph's folder, Markdown |
| Apple Journal | the folder or `.zip` it exports |
| Tomboy, Gnote | the folder of `.note` files |
| Apple Notes | the folder `group.com.apple.notes`, or a copy of it (see below) |
| Microsoft OneNote | `.one` sections, a folder of them, or the notebook's `.zip` from OneNote for the web (see below) |
| Anything else | a folder or `.zip` of Markdown, HTML or CSV files |

Apple Notes has no export of all notes, so its library is read itself (since 0.8.0): the folder `~/Library/Group Containers/group.com.apple.notes`, best a copy made with Notes quit. In the Finder, Go › Go to Folder opens `~/Library/Group Containers`. The folder is only read: the database is neither written to nor locked, and what Notes still keeps in its write-ahead log is read with it. Folders become folders, notes keep their headings, styles, lists, check lists, tables, tags, links to each other, pictures and files, and drawings and scans come as the picture or PDF that Notes keeps of them. Notes locked with a password are named in the report and not imported, those in Recently Deleted are counted. It has been tested on libraries made up after published descriptions, Apple publishing none, and never on a real one. For a few notes, Notes on macOS 26 and later exports a note as Markdown (File › Export as › Markdown), and the import of Markdown folders takes that. What is kept and what is uncertain is in [docs/Design.md](docs/Design.md#apple-notes).

OneNote's sections are read from their own files (`.one`, since 0.9.0), in both forms they have: as OneNote on Windows keeps them, and as OneNote's servers hand them out. OneNote on Windows exports a section with File › Export › Section › OneNote 2010-2016 Section. In OneNote for the web, a right-click on a notebook offers [Export notebook](https://support.microsoft.com/en-us/onenote/export-and-import-onenote-notebooks), for personal accounts, as a zip. [OneDrive leaves notebooks out](https://support.microsoft.com/en-us/onedrive/download-files-and-folders-from-onedrive-or-sharepoint) of what it downloads in a browser. Section groups and sections become folders, pages notes, subpages notes in a folder named after their page. Notes keep their headings, styles, colors, highlights, lists, check boxes and note tags, tables, links to the web and to each other, pictures, files and recordings, dates and author. Drawings in ink are left out, formulas are their text, conflict pages, earlier versions and the recycle bin are left out and counted, and a section with a password is named in the report. A package (`.onepkg`) is refused with what to export instead. The reader was written from Microsoft's published Open Specifications and tested on their worked examples and on sections the tests write, never on a file OneNote made. What is kept and what is uncertain is in [docs/Design.md](docs/Design.md#onenote).

Airtable has no export that holds a whole base, so it is read through its Web API (since 0.7.0), with a personal access token that the host keeps and adds to its requests, the importer never seeing it: a folder for each base, for each table a base over a note for each record, with typed properties, links between records as wiki links, attachments downloaded beside the notes, and grids, galleries and kanbans as table, cards and Kanban views. Airtable's API gives the names and types of the views alone, so their filters, sorts and groups cannot be kept, which the report says. It has been tested on made-up answers written after Airtable's documentation, never on a real Airtable base. The fields and what becomes of each are in [docs/Design.md](docs/Design.md#airtable).

Samsung Notes' own files (`.sdocx`) are refused with the reason: Samsung does not publish what they hold.

Since 0.2.0 the importers use the Swift standard library alone, no Foundation, and Notion's (`ImporterCore`, `NotionImport`) runs as a downloadable plugin compiled to WebAssembly (`Plugin/`): 890 KB with Embedded Swift (347 KB gzip), and it imports the test exports and real ones byte for byte as the linked package does. `NoteAppImport` is written the same way and is not in the plugin yet.

[docs/Design.md](docs/Design.md) describes the design, and the plan with its open items is [Docs/Notion-import-todo.md](https://github.com/Graphite-Note/Graphite/blob/main/Docs/Notion-import-todo.md) in Graphite.

## Using it

```swift
.package(url: "https://github.com/Graphite-Note/Importer.git", exact: "0.9.0")
```

and the product `Importer` in a target's dependencies: `ImporterCore`, `NotionImport`, `NoteAppImport` and `ImporterFileSystem`, which reads and writes files on disk with Foundation. `PortableImporter` is the importers without `ImporterFileSystem`, for hosts with no Foundation. An import, with the host's own source and destination in place of the ones on disk:

```swift
let tree = try await ExportFileTree.reading(zipArchives: [FileRandomAccessSource(url: exportURL)],
                                            named: ["Export.zip"], temporaryStorage: MemoryTemporaryStorage())
let options = NotionHTMLImportOptions(destinationFolder: VaultPath(components: ["Notion"])!, exportName: "Export.zip",
                                      importDate: "2026-11-26", exportYear: 2026)
let result = try await NotionHTMLImporter.importExport(tree, into: FolderImportDestination(vaultFolder: vaultURL),
                                                       options: options)
```

Any app's export, its format recognised from its files:

```swift
let tree = try await ExportFileTree.reading(picked: [exportURL], temporaryStorage: MemoryTemporaryStorage())   // files, zips or folders
let format = await AppImporter.recognise(tree)   // .evernote, .logseq, … or nil
let options = AppImportOptions(destinationFolder: VaultPath(components: ["Evernote"])!, exportName: "Notes.enex",
                               importDate: "2026-12-22")
let result = try await AppImporter.importExport(tree, as: format, into: FolderImportDestination(vaultFolder: vaultURL),
                                                options: options, temporaryStorage: MemoryTemporaryStorage(), exportYear: 2026)
```

The bases of an Airtable token, with the scopes `data.records:read` and `schema.bases:read`. The host's `AirtableTransport` sends each request as a `GET` and adds `Authorization: Bearer …` where `isAirtableAPI` says so, and nowhere else, not after a redirect either:

```swift
let client = AirtableAPIClient(transport: transport, clock: clock)   // the host's, the clock also Notion's
let bases = try await client.bases()   // to let the person choose
let options = AirtableAPIImportOptions(destinationFolder: VaultPath(components: ["Airtable"])!, importDate: "2026-12-23",
                                       baseIdentifiers: [bases[0].identifier])
let result = try await AirtableAPIImporter.importBases(client: client, into: FolderImportDestination(vaultFolder: vaultURL),
                                                       options: options)
```

### The `importer` command

For manual runs on real exports, the package also builds a small command. It imports into a vault folder on disk and prints the report:

```bash
swift run importer notion Export.zip --vault ~/Vault --into Notion
swift run importer auto Notes.enex --vault ~/Vault
swift run importer recognise Takeout.zip
swift run importer apple-notes ~/Desktop/group.com.apple.notes --vault ~/Vault --into "Apple Notes"
swift run importer onenote Notebook.zip --vault ~/Vault --into OneNote
```

`auto` imports in the format it recognises, `recognise` only names it, and a format's own name (`evernote`, `textbundle`, `keep`, `roam`, `logseq`, `markdown`, `html`, `csv`, `tomboy`, `apple-journal`, `apple-notes`, `onenote`) imports as that one. Several parts are given one after the other, an unpacked export as its folder. `--trash` imports the notes in the app's trash too. The command sends no request, so it imports from neither Notion's nor Airtable's API.

## The WebAssembly plugin

`Plugin/` builds the plugin that Graphite (and Obsidian) installs from this repository's releases: a WebAssembly module of `ImporterCore` and `NotionImport` with the calls of `Plugin/Sources/ImporterWasm`, and the JavaScript around it, which reads the picked files by range and writes the vault through the plugin API. The module needs the swift.org toolchain and the Swift SDK for WebAssembly of one version (6.4.2), Xcode's toolchain cannot build it:

```bash
Plugin/build-module.sh embedded Plugin/build/importer.wasm
```

`Plugin/build-plugin.sh` writes the plugin itself (`main.js` with the module inside it, `manifest.json`, `styles.css`), and a version tag whose version `manifest.json` names publishes a release with those files (`.github/workflows/release.yml`), from which Graphite and Obsidian install it. The plugin adds the command "Import Notion's HTML export…" and a settings tab, both opening its import window: the export picked (its zip, or its parts together), the vault folder, a progress bar page by page, Stop, and the report note at the end.

`Plugin/tests/compare-with-linked.sh` imports exports with the `importer` command and with the module in Node, and checks that both vaults hold the same bytes.

## Tests

`swift test`, on macOS and Linux, run for every push with a WebAssembly build of the library targets and of the plugin's module, with Embedded Swift and with the standard library, each compared with the linked package on the test exports (`.github/workflows/tests.yml`). The Notion tests import Obsidian Importer's own test exports and API fixtures (`Tests/Fixtures/Notion` and `Tests/Fixtures/NotionAPI`, MIT) and compare the result with an expected vault and with upstream's expected files, every difference explained in each folder's `Differences.md`. The API tests answer requests with a made-up workspace and a clock whose waits pass at once, so they need no network or token, and Airtable's are answered the same way. Each other format has a made-up export in `Tests/Fixtures` with the vault it must import as, and is imported cut short, in other encodings, from random bytes, with names leading outside the vault and nested thousands deep. The library of Apple Notes among them was written by SQLite, and more are written byte by byte by the tests, damaged and crafted ones too. The sections of OneNote are written byte by byte in both of their forms by a writer in the tests, itself checked against the examples in Microsoft's documents. A made-up Notion export, written by the tests, covers databases, CSV rows, nested parts and the cases the fixtures lack.

## License

MIT (`LICENSE`). Conversion rules ported from Obsidian Importer, Copyright (c) 2023 Obsidian, MIT licensed, keep its notice (`OBSIDIAN-IMPORTER-LICENSE`).
