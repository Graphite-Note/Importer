/**
 * File: AppleNotesImporterTests.swift
 * -----------------------------------
 * Layer: Tests
 * Description: Imports of made-up libraries of Apple's Notes: folders, accounts, styles, lists, tables, links, files,
 *              locked and deleted notes, older versions, and libraries that are damaged or crafted.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import Foundation
import ImporterCore
import ImporterFileSystem
import ImporterTestSupport
@testable import NoteAppImport
import Testing

@Suite("Apple Notes")
struct AppleNotesImporterTests {
    private static let first = madeUpIdentifier("A"), second = madeUpIdentifier("B"), third = madeUpIdentifier("C")
    private static let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 1, 2, 3]

    /// The one note of a library made of `text`, without its properties.
    private func markdown(_ text: NoteText) async throws -> String {
        var library = NotesLibraryBuilder()
        library.addNote("Note", text)
        var written = ""
        try await importing(library.tree) { vault, _ throws in written = try vault.text("Import/Note.md") }
        return written
    }

    // MARK: The library SQLite wrote

    /// The files of the fixture, its database decoded.
    private func fixtureFiles() throws -> [(path: String, bytes: [UInt8])] {
        let folder = fixturesFolder.appendingPathComponent("AppleNotes/export")
        return try relativeFilePaths(under: folder).map { path in
            let data = try Data(contentsOf: folder.appendingPathComponent(path))
            guard path.hasSuffix(".base64") else { return (path, [UInt8](data)) }
            return (String(path.dropLast(7)), [UInt8](try #require(Data(base64Encoded: data, options: .ignoreUnknownCharacters))))
        }
    }

    @Test("A library written by SQLite imports as the expected vault")
    func fixture() async throws {
        try await compareFixture("AppleNotes", tree: tree(try fixtureFiles()), format: .appleNotes)
    }

    @Test("Read where it lies on disk, the library's folder stays as it was, byte for byte")
    func readOnly() async throws {
        let source = try TemporaryVault()
        defer { source.remove() }
        let files = try fixtureFiles()
        for (path, bytes) in files {
            let place = source.folder.appendingPathComponent("group/" + path)
            try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(bytes).write(to: place)
        }
        let tree = try await ExportFileTree.reading(picked: [source.folder.appendingPathComponent("group")], temporaryStorage: MemoryTemporaryStorage())
        try await importing(tree, options: options(into: "AppleNotes", secondsAhead: 3_600)) { vault, result throws in
            try compareWithExpected(vault, of: "AppleNotes")
            #expect(!result.reports("Notes changed its library"))
        }
        #expect(source.filePaths() == files.map { "group/" + $0.path }.sorted())
        for (path, bytes) in files { #expect(try Data(contentsOf: source.folder.appendingPathComponent("group/" + path)) == Data(bytes)) }
    }

    // MARK: Places

    @Test("Folders inside folders, dates and pinned notes")
    func folders() async throws {
        var library = NotesLibraryBuilder()
        let account = library.add(.account, ["ZNAME": .text("iCloud")])
        let outer = library.add(.folder, ["ZTITLE2": .text("Travel: 2025/26"), "ZOWNER": .integer(account)])
        let inner = library.add(.folder, ["ZTITLE2": .text("Japan"), "ZPARENT": .integer(outer), "ZOWNER": .integer(account)])
        library.addNote("Kyoto", NoteText().adding("Kyoto\n", NoteText.paragraph(0)).adding("Temples"), folder: inner,
                        ["ZISPINNED": .integer(1), "ZCREATIONDATE3": .real(700_000_000.7), "ZMODIFICATIONDATE1": .real(700_003_600)])
        library.addNote("Kyoto", NoteText().adding("Another"), folder: inner)
        library.addNote("Loose", NoteText().adding("Text"), folder: outer)
        library.add(.folder, ["ZTITLE2": .text("Recent"), "ZSMARTFOLDERQUERYJSON": .text("{}")])
        library.add(.hashtag, ["ZTITLE": .text("no note")])
        try await importing(library.tree) { vault, result throws in
            #expect(vault.filePaths().filter { $0.hasSuffix(".md") } == [
                "Import/Apple Notes import report.md", "Import/Travel 2025 26/Japan/Kyoto 2.md", "Import/Travel 2025 26/Japan/Kyoto.md", "Import/Travel 2025 26/Loose.md",
            ])
            #expect(try vault.text("Import/Travel 2025 26/Japan/Kyoto.md") == """
                ---
                created: 2023-03-08T20:26:40
                updated: 2023-03-08T21:26:40
                pinned: true
                ---
                Temples

                """)
            #expect(result.reports("1 smart folder (“Recent”)"))
            #expect(result.propertyTypes["created"] == .datetime && result.propertyTypes["pinned"] == .checkbox)
        }
    }

    @Test("A folder for each account when several hold notes")
    func accounts() async throws {
        var library = NotesLibraryBuilder()
        let cloud = library.add(.account, ["ZNAME": .text("iCloud")]), local = library.add(.account, ["ZNAME": .text("On My Mac")])
        let folder = library.add(.folder, ["ZTITLE2": .text("Notes"), "ZOWNER": .integer(cloud)]), other = library.add(.folder, ["ZTITLE2": .text("Notes"), "ZOWNER": .integer(local)])
        library.addNote("One", NoteText().adding("1"), folder: folder)
        library.addNote("Two", NoteText().adding("2"), folder: other, ["ZACCOUNT7": .integer(local)])
        try await importing(library.tree) { vault, _ throws in
            #expect(vault.exists("Import/iCloud/Notes/One.md") && vault.exists("Import/On My Mac/Notes/Two.md"))
        }
    }

    @Test("Folders that are inside each other in a circle end")
    func folderCircle() async throws {
        var library = NotesLibraryBuilder()
        library.add(.folder, ["ZTITLE2": .text("One"), "ZPARENT": .integer(2)])
        library.add(.folder, ["ZTITLE2": .text("Two"), "ZPARENT": .integer(1)])
        library.addNote("Note", NoteText().adding("x"), folder: 1)
        try await importing(library.tree) { vault, _ throws in #expect(vault.exists("Import/Two/One/Note.md")) }
    }

    // MARK: Text

    @Test("Headings, styles, code and quotes")
    func styles() async throws {
        let text = NoteText().adding("Note\n", NoteText.paragraph(0)).adding("Part\n", NoteText.paragraph(1)).adding("Smaller\n", NoteText.paragraph(2))
            .adding("Bold", [], Message.number(5, 1)).adding(" and ").adding("both", [], Message.number(5, 3)).adding(", ").adding("under", [], Message.number(6, 1))
            .adding(", ").adding("struck", [], Message.number(7, 1)).adding(", x").adding("2", [], Message.number(8, 1)).adding("\nnext line\n\n")
            .adding("🎉 marked", [], Message.number(14, 1)).adding("\n").adding("let a = 1\nlet *b* = 2\n", NoteText.paragraph(4)).adding("Quoted\n", NoteText.paragraph(3, Message.number(8, 1)))
            .adding("red", [], Message.bytes(10, Message.float(1, 1) + Message.float(2, 0) + Message.float(3, 0) + Message.float(4, 1)))
        let written = try await markdown(text)
        #expect(written == """
            ## Part

            ### Smaller

            **Bold** and **_both_**, <u>under</u>, ~~struck~~, x<sup>2</sup>\u{20}\u{20}
            next line

            <mark style="background:rgba(154, 109, 215, 0.25)">🎉 marked</mark>

            ```
            let a = 1
            let *b* = 2
            ```

            > Quoted

            ~={#ff0000}red=~

            """)
    }

    @Test("Lists of every kind by their indents")
    func lists() async throws {
        let written = try await markdown(NoteText()
            .adding("one\n", NoteText.paragraph(100)).adding("inner\n", NoteText.paragraph(101, indent: 1)).adding("deep\n", NoteText.paragraph(102, indent: 2)).adding("two\n", NoteText.paragraph(100))
            .adding("three\n", NoteText.paragraph(102, Message.number(7, 3))).adding("four\n", NoteText.paragraph(102))
            .adding("done\n", NoteText.paragraph(103, isDone: true)).adding("open\n", NoteText.paragraph(103, indent: 1, isDone: false)).adding("After"))
        #expect(written == """
            - one
                - inner
                    1. deep
            - two

            3. three
            4. four

            - [x] done
                - [ ] open

            After

            """)
    }

    @Test("Links to addresses, to notes by both forms, and tags")
    func links() async throws {
        var library = NotesLibraryBuilder()
        let note = library.addNote("Start", NoteText().adding("See ").adding("the site", [], Message.text(9, "https://example.com/a b")).adding(", ")
            .adding("that note", [], Message.text(9, "applenotes://showNote?identifier=\(Self.second.lowercased())")).adding(", ")
            .adding("part", [], Message.text(9, "applenotes:note/\(Self.second)?ownerIdentifier=x")).adding(", ").adding(attachment: "LINK", type: "com.apple.notes.inlinetextattachment.link")
            .adding(", ").adding("gone", [], Message.text(9, "applenotes:note/\(Self.third)")).adding(", ")
            .adding("run", [], Message.text(9, "javascript:alert(1)")).adding("\nabout").adding(attachment: "TAG", type: "com.apple.notes.inlinetextattachment.hashtag").adding("so ")
            .adding(attachment: "NAME", type: "com.apple.notes.inlinetextattachment.mention").adding(" 2+2").adding(attachment: "SUM", type: "com.apple.notes.inlinetextattachment.calculateresult")
            .adding(attachment: "NEW", type: "com.apple.notes.inlinetextattachment.future"), identifier: Self.first)
        library.addNote("Target [1]", NoteText().adding("x"), identifier: Self.second)
        library.addAttachment("com.apple.notes.inlinetextattachment.link", "LINK", note: note, ["ZALTTEXT": .text("Target [1]"), "ZTOKENCONTENTIDENTIFIER": .text("applenotes:note/\(Self.second)")])
        library.addAttachment("com.apple.notes.inlinetextattachment.hashtag", "TAG", note: note, ["ZALTTEXT": .text("#trip")])
        library.addAttachment("com.apple.notes.inlinetextattachment.mention", "NAME", note: note, ["ZALTTEXT": .text("@Ada")])
        library.addAttachment("com.apple.notes.inlinetextattachment.calculateresult", "SUM", note: note, ["ZALTTEXT": .text("\u{200E} = 4")])
        library.addAttachment("com.apple.notes.inlinetextattachment.future", "NEW", note: note, ["ZALTTEXT": .text(" new")])
        try await importing(library.tree) { vault, result throws in
            let written = try vault.text("Import/Start.md")
            #expect(written == """
                See [the site](<https://example.com/a b>), [[Target 1|that note]], [[Target 1|part]], [[Target 1|Target 1]], [gone](applenotes:note/\(Self.third)), run\u{20}\u{20}
                about #trip so @Ada 2+2 = 4 new

                """)
            #expect(result.reports("a link to a note that was not imported"))
            #expect(result.reports("inlinetextattachment.future"))
            #expect(result.reports("leads nowhere outside the Mac"))
        }
    }

    // MARK: Tables

    @Test("A table's rows and columns in their order, one row taken out")
    func table() async throws {
        let cells: [(row: UInt8, column: UInt8, text: NoteText)] = [
            (2, 1, NoteText().adding("b1")), (1, 2, NoteText().adding("a", [], Message.number(5, 1)).adding(" | 2")), (1, 1, NoteText().adding("a1")), (3, 1, NoteText().adding("gone")),
            (4, 2, NoteText().adding("two\nlines").adding(attachment: "TAG", type: "com.apple.notes.inlinetextattachment.hashtag")),
        ]
        var library = NotesLibraryBuilder()
        let note = library.addNote("Note", NoteText().adding("Before\n").adding(attachment: "TABLE", type: "com.apple.notes.table").adding("\nAfter"))
        let message = MergeableObjectsBuilder.table(cells, rows: [1, 3, 2, 4], columns: [1, 2], removed: [3], direction: "CRTableColumnDirectionRightToLeft")
        library.addAttachment("com.apple.notes.table", "TABLE", note: note, ["ZMERGEABLEDATA1": .blob(gzip(message))])
        library.addAttachment("com.apple.notes.inlinetextattachment.hashtag", "TAG", note: note, ["ZALTTEXT": .text("#cell")])
        try await importing(library.tree) { vault, result throws in
            let written = try vault.text("Import/Note.md")
            #expect(written == """
                Before

                | a1 | **a** \\| 2 |
                | --- | --- |
                | b1 |  |
                |  | two<br>lines #cell |

                After

                """)
            #expect(result.reports("runs from right to left"))
        }
    }

    @Test("A table that cannot be read is marked in its place")
    func damagedTable() async throws {
        for data in [SQLiteValue.null, .blob([1, 2, 3]), .blob(gzip([0xFF, 0xFF])), .blob(gzip(Message.bytes(2, Message.bytes(3, Message.bytes(3, []))))),
                     .blob(gzip(MergeableObjectsBuilder.table([], rows: (0..<250).map { $0 }, columns: [1])).dropLast(9))] {
            var library = NotesLibraryBuilder()
            let note = library.addNote("Note", NoteText().adding(attachment: "TABLE", type: "com.apple.notes.table"))
            library.addAttachment("com.apple.notes.table", "TABLE", note: note, ["ZMERGEABLEDATA1": data])
            try await importing(library.tree) { vault, result throws in
                #expect(try vault.text("Import/Note.md") == "_(table not read)_\n")
                #expect(result.reports("a table could not be read"))
            }
        }
    }

    // MARK: Files

    @Test("Pictures, recordings, drawings, scans, galleries and web pages")
    func files() async throws {
        var library = NotesLibraryBuilder()
        var text = NoteText()
        for (identifier, type) in [("PHOTO", "public.jpeg"), ("SOUND", "com.apple.m4a-audio"), ("DRAWING", "com.apple.paper"), ("SCAN", "com.apple.paper.doc.scan"),
                                   ("GALLERY", "com.apple.notes.gallery"), ("SITE", "public.url"), ("LOST", "public.png"), ("SMALL", "public.heic"), ("STRANGE", "com.example.unknown")] {
            text = text.adding(attachment: identifier, type: type).adding("\n")
        }
        let note = library.addNote("Files", text)
        let photo = library.addMedia("MEDIA-1", fileName: "Beach.jpeg", ["ZGENERATION1": .text("1_NEW")])
        library.addAttachment("public.jpeg", "PHOTO", note: note, ["ZMEDIA": .integer(photo)])
        let sound = library.addMedia("MEDIA-2", fileName: "Recording.m4a")
        library.addAttachment("com.apple.m4a-audio", "SOUND", note: note, ["ZMEDIA": .integer(sound), "ZADDITIONALINDEXABLETEXT": .text("Hello there.")])
        library.addAttachment("com.apple.paper", "DRAWING", note: note, ["ZFALLBACKIMAGEGENERATION": .text("2_B")])
        let scan = library.addAttachment("com.apple.paper.doc.scan", "SCAN", note: note, ["ZTITLE": .text("Receipt")])
        library.addAttachment("public.jpeg", "SCANPAGE", note: note, ["ZPARENTATTACHMENT": .integer(scan)])
        let gallery = library.addAttachment("com.apple.notes.gallery", "GALLERY", note: note, ["ZMERGEABLEDATA1": .blob(gzip(MergeableObjectsBuilder.gallery(["PAGE-2", "PAGE-1"])))])
        for number in [1, 2] {
            let media = library.addMedia("MEDIA-P\(number)", fileName: "Page \(number).png")
            library.addAttachment("public.png", "PAGE-\(number)", note: note, ["ZMEDIA": .integer(media), "ZPARENTATTACHMENT": .integer(gallery)])
        }
        library.addAttachment("public.url", "SITE", note: note, ["ZURLSTRING": .text("https://example.com/"), "ZTITLE": .text("An example")])
        let lost = library.addMedia("MEDIA-3", fileName: "Lost.png")
        library.addAttachment("public.png", "LOST", note: note, ["ZMEDIA": .integer(lost)])
        let small = library.addMedia("MEDIA-4", fileName: "Small.heic")
        library.addAttachment("public.heic", Self.first, note: note, ["ZMEDIA": .integer(small), "ZTITLE": .text("Not in the text")])
        library.addAttachment("com.example.unknown", "STRANGE", note: note)
        library.files = [
            ("Accounts/X/Media/MEDIA-1/1_OLD/Beach.jpeg", [0xFF, 0xD8, 0xFF, 1]), ("Accounts/X/Media/MEDIA-1/1_NEW/Beach.jpeg", [0xFF, 0xD8, 0xFF, 2]),
            ("Accounts/X/Media/MEDIA-2/Recording.m4a", [5]), ("Accounts/X/FallbackImages/DRAWING/1_A/FallbackImage.png", [0]),
            ("Accounts/X/FallbackImages/DRAWING/2_B/FallbackImage.jpg", Self.png), ("Accounts/X/FallbackPDFs/SCAN/1_A/FallbackPDF.pdf", Array("%PDF-1".utf8)),
            ("Accounts/X/FallbackImages/SCANPAGE.jpg", Self.png), ("Accounts/X/Media/MEDIA-P1/Page 1.png", [1]), ("Accounts/X/Media/MEDIA-P2/Page 2.png", [2]),
            ("Accounts/X/Previews/\(Self.first)-1-192x144-0.png", [1, 2]), ("Accounts/X/Previews/\(Self.first)-2-384x288-0.png", Self.png),
            ("Accounts/X/Previews/\(Self.first)-2-384x288-1.png", [UInt8](repeating: 1, count: 50)), ("Accounts/X/Media/UNUSED/Old.txt", [1]),
        ]
        try await importing(library.tree) { vault, result throws in
            let written = try vault.text("Import/Files.md")
            #expect(written == """
                ![[Beach.jpeg]]

                ![[Recording.m4a]]

                > [!quote]- Transcript
                > Hello there.

                ![[Drawing.png]]

                ![[Receipt.pdf]]

                ![[Page 2.png]]\u{20}\u{20}
                ![[Page 1.png]]

                [An example](https://example.com/)\u{20}\u{20}
                _(not in the library: Lost.png)_\u{20}\u{20}
                _(attachment not found)_\u{20}\u{20}
                _(not in the library: com.example.unknown)_

                ![[Not in the text.png]]

                """)
            let folder = vault.folder.appendingPathComponent("Import/Attachments")
            #expect(relativeFilePaths(under: folder) == ["Beach.jpeg", "Drawing.png", "Not in the text.png", "Page 1.png", "Page 2.png", "Receipt.pdf", "Recording.m4a"])
            #expect(try [UInt8](Data(contentsOf: folder.appendingPathComponent("Beach.jpeg"))) == [0xFF, 0xD8, 0xFF, 2])
            #expect(try [UInt8](Data(contentsOf: folder.appendingPathComponent("Drawing.png"))) == Self.png)
            #expect(result.reports("Lost.png") && result.reports("com.example.unknown") && result.reports("small preview") && result.reports("an attachment the database does not hold"))
            #expect(result.reports("without showing them in its text"))
            #expect(result.reports("picture or file") || result.reports("pictures or files"))
        }
    }

    // MARK: Notes left out

    @Test("Locked, deleted and emptied notes are reported, none of them written")
    func leftOut() async throws {
        var library = NotesLibraryBuilder()
        let folder = library.add(.folder, ["ZTITLE2": .text("Private")])
        let deleted = library.add(.folder, ["ZTITLE2": .text("Recently Deleted"), "ZFOLDERTYPE": .integer(1)])
        let other = library.add(.folder, ["ZTITLE2": .text("Recently Deleted"), "ZIDENTIFIER": .text("TrashFolder-LocalAccount")])
        library.addNote("Secret", data: [9, 9, 9], folder: folder, ["ZISPASSWORDPROTECTED": .integer(1)])
        library.addNote("Old", NoteText().adding("old"), folder: deleted)
        library.addNote("Older", NoteText().adding("older"), folder: other)
        library.addNote("Going", NoteText().adding("x"), folder: folder, ["ZMARKEDFORDELETION": .integer(1)])
        library.addNote("Kept", NoteText().adding("kept"), folder: folder)
        library.add(.note, ["ZIDENTIFIER": .text(Self.third)])
        try await importing(library.tree) { vault, result throws in
            #expect(vault.filePaths().filter { $0.hasSuffix(".md") } == ["Import/Apple Notes import report.md", "Import/Private/Kept.md"])
            #expect(result.reports("the note “Secret” in “Private” is locked"))
            #expect(result.reports("3 notes in Recently Deleted"))
            #expect(result.reports("1 record without title"))
        }
        try await importing(library.tree, options: options(trash: true)) { vault, _ throws in
            #expect(vault.exists("Import/Trash/Old.md") && vault.exists("Import/Trash/Older.md") && vault.exists("Import/Trash/Private/Going.md"))
        }
    }

    @Test("A note without a text, or with one that cannot be read, is still there")
    func unreadableText() async throws {
        let sound = gzip(NoteText().adding("text").document)
        var library = NotesLibraryBuilder()
        library.addNote("Absent", nil)
        library.addNote("Not compressed", data: [1, 2, 3])
        library.addNote("Cut", data: Array(sound.dropLast(3)))
        library.addNote("Other form", data: gzip(Message.number(1, 5)))
        library.addNote("Large", data: Self.gzipBomb)
        library.addNote("Changed", data: sound.dropLast(8) + [1, 2, 3, 4] + sound.suffix(4))
        library.addNote("Good", data: sound)
        try await importing(library.tree) { vault, result throws in
            for name in ["Absent", "Not compressed", "Cut", "Other form", "Large", "Changed"] { #expect(try vault.text("Import/\(name).md").isEmpty) }
            #expect(try vault.text("Import/Good.md") == "text\n")
            #expect(result.reports("no text of this note") && result.reports("not compressed as gzip") && result.reports("data ends before its last block"))
            #expect(result.reports("larger than 32 MB") && result.reports("not in the form") && result.reports("compressed data is damaged"))
        }
    }

    /// 100 MB of one byte in 160 KB: a block that writes a zero and then, 13 bits each, 258 more like it.
    private static var gzipBomb: [UInt8] {
        var bytes: [UInt8] = []
        var pending = 0, count = 0
        func add(_ bits: String) {
            for bit in bits {
                if bit == "1" { pending |= 1 << count }
                count += 1
                if count == 8 {
                    bytes.append(UInt8(pending))
                    pending = 0
                    count = 0
                }
            }
        }
        // The last block, of the fixed code, with the literal 0. Then eight matches at a time, which are whole bytes.
        add("1" + "10" + "00110000")
        let start = bytes
        bytes = []
        let (firstPending, firstCount) = (pending, count)
        for _ in 0..<8 { add("11000101" + "00000") }
        precondition(count == firstCount && pending == firstPending)
        let repeated = bytes
        return [0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 0x13] + start + (0..<50_000).flatMap { _ in repeated } + [UInt8](repeating: 0, count: 16)
    }

    // MARK: Versions and changes

    @Test("Older column names, other entity numbers, and folders named by a table between them and the notes")
    func olderVersion() async throws {
        var library = NotesLibraryBuilder()
        library.entityOffset = 7
        library.columns = ["Z_PK", "Z_ENT", "ZTITLE", "ZTITLE1", "ZIDENTIFIER", "ZTYPEUTI", "ZNOTE", "ZMEDIA", "ZFILENAME", "ZMERGEABLEDATA", "ZCREATIONDATE", "ZMODIFICATIONDATE", "ZISPASSWORDPROTECTED"]
        let folder = library.add(.folder, ["ZTITLE": .text("School")])
        let deleted = library.add(.folder, ["ZTITLE": .text("Deleted"), "ZIDENTIFIER": .text("TrashFolder-CloudKit")])
        let note = library.addNote("Lesson", NoteText().adding(attachment: "TABLE", type: "com.apple.notes.table"), ["ZCREATIONDATE": .integer(500_000_000)])
        let old = library.addNote("Old", NoteText().adding("x"))
        library.addAttachment("com.apple.notes.table", "TABLE", note: note,
                              ["ZMERGEABLEDATA": .blob(gzip(MergeableObjectsBuilder.table([(1, 1, NoteText().adding("cell"))], rows: [1], columns: [1])))])
        library.moreTables = [SQLiteFileBuilder.Table(name: "Z_19NOTES", columns: ["Z_19FOLDERS", "Z_16NOTES"], rows: [
            (1, [.integer(folder), .integer(note)]), (2, [.integer(deleted), .integer(old)]),
        ])]
        try await importing(library.tree) { vault, result throws in
            #expect(try vault.text("Import/School/Lesson.md") == "---\ncreated: 2016-11-05T00:53:20\n---\n| cell |\n| --- |\n")
            #expect(!vault.exists("Import/Old.md") && result.reports("1 note in Recently Deleted"))
        }
    }

    @Test("Notes still in the write-ahead log are imported, and a missing or damaged log is said")
    func writeAheadLog() async throws {
        var library = NotesLibraryBuilder()
        library.addNote("Before", NoteText().adding("saved"))
        let old = library.database.bytes()
        for number in 0..<30 { library.addNote("After \(number)", NoteText().adding(String(repeating: "in the log ", count: 200))) }
        let new = library.database.bytes()
        let log = SQLiteFileBuilder.writeAheadLog(from: old, to: new, pageSize: 1_024)
        try await importing(library.tree(database: old, log: log)) { vault, result throws in
            #expect(result.report.writtenCount(of: .note) == 31)
            #expect(try vault.text("Import/After 29.md").count == 2_200)
        }
        try await importing(library.tree(database: old, log: nil)) { _, result throws in
            #expect(result.report.writtenCount(of: .note) == 1 && result.reports("there is no NoteStore.sqlite-wal"))
        }
        try await importing(library.tree(database: old, log: [UInt8](repeating: 3, count: 2_000))) { _, result throws in
            #expect(result.report.writtenCount(of: .note) == 1 && result.reports("could not be read (it is no write-ahead log of SQLite)"))
        }
    }

    @Test("A library that changes while it is read is said to have changed")
    func changesMeanwhile() async throws {
        var library = NotesLibraryBuilder()
        library.addNote("Note", NoteText().adding("x"))
        let bytes = library.database.bytes()
        for grows in [false, true] {
            let opened = Counter()
            let file = ExportFile(pathComponents: ["NoteStore.sqlite"], size: UInt64(bytes.count), origin: "NoteStore.sqlite", sourceOpener: {
                MemoryRandomAccessSource(await opened.next() > 1 && grows ? bytes + bytes : bytes)
            }, opener: { PieceReader(bytes: bytes, pieceSize: 100) })
            try await importing(ExportFileTree(files: [file], skippedEntries: [])) { _, result throws in
                #expect(result.reports("Notes changed its library while it was read") == grows)
            }
        }
    }

    private actor Counter {
        private var count = 0

        func next() -> Int {
            count += 1
            return count
        }
    }

    // MARK: Refused, damaged and crafted

    @Test("What is no library of Notes is refused with what to choose")
    func refused() async throws {
        let empty = SQLiteFileBuilder(tables: [SQLiteFileBuilder.Table(name: "OTHER", columns: ["Z_PK"], rows: [])]).bytes()
        for bytes in [[], [1, 2, 3], empty] {
            do {
                try await importing(tree([(path: "NoteStore.sqlite", bytes: bytes)])) { _, _ throws in }
                Issue.record("It was imported")
            } catch let AppImportError.unsupported(reason) {
                #expect(reason.contains("NoteStore.sqlite"))
            }
        }
    }

    @Test("The library nearest the top is read, a copy inside it named")
    func twoLibraries() async throws {
        var library = NotesLibraryBuilder()
        library.addNote("Note", NoteText().adding("x"))
        library.files = [("Backup/NoteStore.sqlite", [1]), ("Accounts/X/Media/M/page.enex", [1])]
        #expect(await AppImporter.recognise(library.tree) == .appleNotes)
        try await importing(library.tree) { vault, result throws in
            #expect(vault.exists("Import/Note.md") && result.reports("Backup/NoteStore.sqlite is another library"))
        }
    }

    /// A library with something of everything.
    private var everything: NotesLibraryBuilder {
        var library = NotesLibraryBuilder(pageSize: 512)
        let folder = library.add(.folder, ["ZTITLE2": .text("Folder")])
        let note = library.addNote("Note", NoteText().adding("Note\n", NoteText.paragraph(0)).adding("item\n", NoteText.paragraph(100, indent: 1)).adding("bold", [], Message.number(5, 1))
            .adding(attachment: "TABLE", type: "com.apple.notes.table").adding(attachment: "GALLERY", type: "com.apple.notes.gallery"), folder: folder, identifier: Self.first)
        library.addAttachment("com.apple.notes.table", "TABLE", note: note, ["ZMERGEABLEDATA1": .blob(gzip(MergeableObjectsBuilder.table([(1, 1, NoteText().adding("cell"))], rows: [1, 2], columns: [1])))])
        library.addAttachment("com.apple.notes.gallery", "GALLERY", note: note, ["ZMERGEABLEDATA1": .blob(gzip(MergeableObjectsBuilder.gallery(["PAGE"])))])
        let media = library.addMedia("MEDIA", fileName: "../../Page.png")
        library.addAttachment("public.png", "PAGE", note: note, ["ZMEDIA": .integer(media)])
        library.files = [("Accounts/X/Media/MEDIA/Page.png", [1])]
        return library
    }

    @Test("A database cut short or with bytes changed anywhere imports what is left, inside its folder")
    func damaged() async throws {
        let library = everything
        let whole = library.database.bytes()
        var generator = SeededGenerator(state: 5)
        for round in 0..<200 {
            var bytes = whole
            if round % 4 == 0 {
                bytes = Array(whole.prefix(Int.random(in: 0..<whole.count, using: &generator)))
            } else {
                for _ in 0..<(round % 8) { bytes[Int.random(in: 100..<whole.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator) }
            }
            do {
                try await importing(library.tree(database: bytes, log: nil)) { vault, _ throws in
                    #expect(vault.filePaths().allSatisfy { $0.hasPrefix("Import/") || $0 == ".obsidian/types.json" })
                }
            } catch is AppImportError {
                // Refused with a reason.
            }
        }
    }

    @Test("Messages with bytes changed anywhere are read as far as they go")
    func damagedMessages() async throws {
        let note = NoteText().adding("Title\n", NoteText.paragraph(0)).adding("done\n", NoteText.paragraph(103, indent: 2, isDone: true)).adding("bold", [], Message.number(5, 1)).document
        let table = MergeableObjectsBuilder.table([(1, 1, NoteText().adding("cell")), (2, 1, NoteText().adding("other"))], rows: [1, 2], columns: [1, 2])
        let gallery = MergeableObjectsBuilder.gallery(["ONE", "TWO"])
        for whole in [note, table, gallery] {
            for place in whole.indices {
                for value: UInt8 in [0, 0x7F, 0x80, 0xFF] {
                    var bytes = whole
                    bytes[place] = value
                    var findings = ReaderFindings()
                    _ = try? AppleNotesText.ofNote(ProtobufMessage(bytes), findings: &findings)
                    _ = try? AppleNotesTable(ProtobufMessage(bytes), findings: &findings)
                    _ = try? AppleNotesGallery.attachments(in: ProtobufMessage(bytes))
                }
            }
        }
    }

    @Test("Runs longer than the text, of no length, and lists and quotes of any depth")
    func strangeRuns() async throws {
        var findings = ReaderFindings()
        func paragraphs(_ text: String, _ runs: [[UInt8]]) -> [AppleNotesText.Paragraph] {
            AppleNotesText(ProtobufMessage(Message.text(2, text) + runs.flatMap { Message.bytes(5, $0) }), findings: &findings).paragraphs
        }
        #expect(paragraphs("abc", [Message.number(1, .max) + Message.number(5, 1)]).first?.pieces.first?.style.isBold == true)
        #expect(paragraphs("abc", [Message.number(1, -5), Message.number(1, 0), Message.number(1, 1)]).first?.plainText == "abc")
        #expect(paragraphs("a\n\nb", []).count == 3)
        let deep = NoteText.paragraph(100, indent: .max, Message.number(8, .max))
        var text = NoteText()
        for depth in 0..<200 { text = text.adding("x\n", NoteText.paragraph(100, indent: 199 - depth)).adding("y\n", deep) }
        #expect(try await markdown(text).isEmpty == false)
        let styled = Message.number(1, 3) + Message.bytes(3, Message.text(1, "Papyrus")) + Message.number(13, 5) + Message.number(99, 1)
        #expect(paragraphs("abc", [styled]).first?.plainText == "abc")
        #expect(findings.saidOnce.count == 1 && findings.counted.contains { $0.finding.message.contains("font") } && findings.counted.contains { $0.finding.message.contains("number 99") })
        // A run that ends between the two units of a character has it whole.
        #expect(paragraphs("🎉b", [Message.number(1, 1), Message.number(1, 2) + Message.number(5, 1)]).first?.pieces.map { $0.text } == ["🎉", "b"])
    }

    @Test("A small table that claims many cells is refused")
    func manyCells() async throws {
        var builder = MergeableObjectsBuilder()
        let item = Message.bytes(1, Message.bytes(1, (0..<3_000).flatMap { Message.bytes(2, Message.bytes(2, [UInt8($0 >> 8), UInt8($0 & 0xFF)])) }))
        var identifiers: [(Int, Int)] = []
        for number in 0..<3_000 {
            let object = builder.addIdentifier([UInt8(number >> 8), UInt8(number & 0xFF)])
            identifiers.append((object, object))
        }
        let set = builder.add(Message.bytes(16, item + Message.bytes(2, MergeableObjectsBuilder.pairs(identifiers))))
        _ = builder.addMap(kind: 1, [(1, MergeableObjectsBuilder.reference(set)), (2, MergeableObjectsBuilder.reference(set))])
        var findings = ReaderFindings()
        #expect(throws: ReportedError.self) { try AppleNotesTable(ProtobufMessage(builder.message), findings: &findings) }
    }
}
