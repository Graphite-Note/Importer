/**
 * File: OneNoteImporterTests.swift
 * --------------------------------
 * Layer: Tests
 * Description: Imports of made-up OneNote sections in both forms: the example page of the published document, styles,
 *              lists, tags, tables, links, files, subpages, groups, what is left out, and damaged and crafted sections.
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
import Synchronization
import Testing

@Suite("OneNote")
struct OneNoteImporterTests {
    private static let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 1, 2, 3]

    private func property(_ identifier: UInt32, _ value: OneNoteTestValue) -> OneNoteTestProperty {
        OneNoteTestProperty(identifier, value)
    }

    /// An export of one section, `S.one`.
    private func export(_ pages: [OneNotePageBuilder], _ form: OneNoteTestForm = .package) -> ExportFileTree {
        tree([(path: "S.one", bytes: OneNoteSectionBuilder(pages).bytes(form))])
    }

    /// The body of the note a page becomes, the same from both forms, and the report.
    private func imported(_ page: OneNotePageBuilder) async throws -> (body: String, messages: [String]) {
        var bodies: [String] = [], messages: [String] = []
        for form in OneNoteTestForm.allCases {
            try await importing(export([page], form)) { vault, result throws in
                bodies.append(try vault.text("Import/S/Page.md"))
                messages = result.report.findings.map { $0.message }
            }
        }
        #expect(bodies[0] == bodies[1])
        return (bodies[1], messages)
    }

    // MARK: The example of the document

    @Test("The section and page of MS-ONE 3.1 import as a note with its title, its times, its author and its bold word", arguments: OneNoteTestForm.allCases)
    func documentedPage(_ form: OneNoteTestForm) async throws {
        let bytes = form.bytes([OneNoteExampleSection.section, OneNoteExampleSection.page])
        let export = tree([(path: "Example.one", bytes: bytes)])
        #expect(await AppImporter.recognise(export) == .oneNote)
        try await importing(export, options: options(secondsAhead: 0)) { vault, result throws in
            let note = try vault.text("Import/Example/Page Title.md")
            #expect(note == """
            ---
            created: 2010-01-01T12:00:00
            updated: 2010-01-01T13:00:00
            author: Microsoft
            ---
            Text **with** formatting

            """)
            #expect(result.report.findings.map { $0.message } == [])
        }
    }

    // MARK: Text

    @Test("Bold, italic, underlined, struck out, raised, lowered, colored and highlighted text")
    func styles() async throws {
        var page = OneNotePageBuilder(number: 1, title: "Page")
        let text = page.paragraph([
            .styled("bold", OneNoteProperty.bold), OneNoteTestRun(" "), .styled("italic", OneNoteProperty.italic), OneNoteTestRun(" "),
            .styled("under", OneNoteProperty.underline), OneNoteTestRun(" "), .styled("struck", OneNoteProperty.strikethrough), OneNoteTestRun(" x"),
            .styled("2", OneNoteProperty.superscript), OneNoteTestRun(" H"), .styled("2", OneNoteProperty.subscript), OneNoteTestRun(" "),
            // Blue in the highest of the three bytes (2.2.8), then a default color, which is none.
            OneNoteTestRun("blue", [property(OneNoteProperty.fontColor, .integer(0x00FF_0000))]), OneNoteTestRun(" "),
            OneNoteTestRun("default", [property(OneNoteProperty.fontColor, .integer(0xFF00_0000))]), OneNoteTestRun(" "),
            OneNoteTestRun("marked", [property(OneNoteProperty.highlight, .integer(0x0000_FFFF))]),
        ])
        page.outline([page.line(text)])
        let body = try await imported(page).body
        #expect(body.contains("**bold** _italic_ <u>under</u> ~~struck~~ x<sup>2</sup> H<sub>2</sub>"))
        #expect(body.contains(" ~={#0000ff}blue=~ default "))
        #expect(body.contains("==marked=="))
    }

    @Test("Headings, code, quotes and lines by the names of their styles, lines of plain text together, an empty one between")
    func paragraphStyles() async throws {
        var page = OneNotePageBuilder(number: 1, title: "Page")
        let heading = page.style("h1", [property(OneNoteProperty.bold, .flag(true))]), second = page.style("h2"), code = page.style("code")
        let quote = page.style("blockquote"), plain = page.style("p"), own = page.style("Mine", [property(OneNoteProperty.italic, .flag(true))])
        page.outline([
            page.line("Top", style: heading), page.line("one", style: plain), page.line("two", style: plain), page.line("", style: plain), page.line("three"),
            page.line("Below", style: second), page.line("let a = 1", style: code), page.line("  *b*", style: code), page.line("said", style: quote),
            page.line("leaning", style: own),
        ])
        let body = try await imported(page).body
        #expect(body.contains("# Top\n\none  \ntwo\n\nthree\n\n## Below\n\n```\nlet a = 1\n  *b*\n```\n\n> said\n\n_leaning_\n"))
    }

    @Test("Text in UTF-16 with characters of two units, line breaks inside a paragraph, and runs that end nowhere sensible")
    func units() async throws {
        var page = OneNotePageBuilder(number: 1, title: "Page")
        let format = page.add(OneNoteTestKind.style, [property(OneNoteProperty.bold, .flag(true))])
        func text(_ ends: [UInt32]) -> [OneNoteTestProperty] {
            [property(OneNoteProperty.richEditTextUnicode, .text("a😀b\u{B}c")), property(OneNoteProperty.textRunIndex, .integers(ends)),
             property(OneNoteProperty.textRunFormatting, .objects([.null, format]))]
        }
        // Between the two halves of a character, past the end, and backwards.
        for ends in [[2, 4], [900, 2], [3, 1, 3]] as [[UInt32]] { page.outline([page.line(page.add(OneNoteKind.richText, text(ends)))]) }
        page.outline([page.line(page.add(OneNoteKind.richText, [property(OneNoteProperty.textExtendedAscii, .data([0x93, 0x63, 0xE9, 0x94, 0x80, 0]))]))])
        let body = try await imported(page).body
        #expect(body.contains("a😀**b**") && body.contains("“cé”€") && !body.contains("\u{FFFD}"))
    }

    @Test("Centered text, a formula and an object in a line are written as text and reported")
    func simplified() async throws {
        var page = OneNotePageBuilder(number: 1, title: "Page")
        page.outline([
            page.line(page.paragraph([OneNoteTestRun("middle")], [property(OneNoteProperty.paragraphAlignment, .byte(1))])),
            page.line(page.paragraph([OneNoteTestRun("so "), .styled("𝑥=1", OneNoteProperty.mathFormatting)])),
            page.line(page.paragraph([OneNoteTestRun("an "), .styled("\u{FFFC}", OneNoteProperty.textRunIsEmbeddedObject), OneNoteTestRun(" object")])),
            page.line(page.paragraph([OneNoteTestRun("seen "), .styled("unseen", OneNoteProperty.hidden)])),
        ])
        let (body, messages) = try await imported(page)
        #expect(body.contains("middle") && body.contains("so 𝑥=1") && body.contains("object") && body.contains("seen") && !body.contains("unseen") && !body.contains("\u{FFFC}"))
        for words in ["centered", "a formula was written as its text", "an object inside a line", "text OneNote keeps hidden"] {
            #expect(messages.contains { $0.contains(words) }, "\(words)")
        }
    }

    // MARK: Lists and tags

    @Test("Bullets and numbers with items below items, a list that goes on, one that starts anew, and letters")
    func lists() async throws {
        var page = OneNotePageBuilder(number: 1, title: "Page")
        let inner = [page.line("inner", list: page.list(nil)), page.line("deep", list: page.list(4))]
        page.outline([
            page.line("bullet", list: page.list(nil), children: inner), page.line("next", list: page.list(nil)),
            page.line("one", list: page.list(0)), page.line("two", list: page.list(0)), page.line("between"),
            page.line("three", list: page.list(0)), page.line("ten", list: page.list(0, restart: 10)),
        ])
        let (body, messages) = try await imported(page)
        #expect(body.contains("- bullet\n    - inner\n"))
        #expect(body.contains("- next\n") && body.contains("1. one\n2. two\n\nbetween\n\n3. three\n"))
        #expect(body.contains("10. ten") && body.contains("1. deep"))
        #expect(messages.contains { $0.contains("letters and Roman numerals") })
    }

    @Test("A group stands for the lines in it (2.2.22), and indented lines outside a list are reported")
    func groups() async throws {
        var page = OneNotePageBuilder(number: 1, title: "Page")
        let group = page.add(OneNoteKind.outlineGroup, [property(OneNoteProperty.elementChildNodes, .objects([page.line("in a group")]))])
        page.outline([group, page.line("above", children: [page.line("indented")])])
        let (body, messages) = try await imported(page)
        #expect(body.contains("in a group  \nabove\n\nindented"))
        #expect(messages.contains { $0.contains("the indent of lines outside a list") })
    }

    @Test("Note tags: check boxes, done or not, tags after the text, and a task with its day")
    func noteTags() async throws {
        var page = OneNotePageBuilder(number: 1, title: "Page")
        let toDo = page.tag("To Do", shape: 3), important = page.tag("Important", shape: 13), question = page.tag("Question for later", shape: 15)
        let checked = page.tag("Call back", shape: 1)
        let task = [property(OneNoteProperty.actionItemType, .short(102)), property(OneNoteProperty.noteTagShape, .short(3)),
                    property(OneNoteProperty.taskTagDueDate, .integer(OneNoteTestTime.oneOClock)), property(OneNoteProperty.actionItemStatus, .short(0))]
        page.outline([
            page.line("open", tags: [OneNotePageBuilder.state(toDo)]), page.line("closed", tags: [OneNotePageBuilder.state(toDo, isDone: true)]),
            page.line("star", tags: [OneNotePageBuilder.state(important), OneNotePageBuilder.state(question)]),
            page.line("ring", tags: [OneNotePageBuilder.state(checked)]), page.line("report", tags: [task]),
        ])
        let (body, messages) = try await imported(page)
        #expect(!messages.contains { $0.contains("To Do") })
        #expect(body.contains("- [ ] open\n- [x] closed\n"))
        #expect(body.contains("star #") && body.lowercased().contains("#important") && body.lowercased().contains("question"))
        #expect(body.contains("- [ ] ring #") && body.contains("(due 2010-01-01)"))
    }

    // MARK: Tables

    @Test("A table with styles, two lines in a cell, a list, a check box and a table in cells")
    func tables() async throws {
        var page = OneNotePageBuilder(number: 1, title: "Page")
        let bold = page.line(page.paragraph([.styled("Name", OneNoteProperty.bold)]))
        let inner = page.line(page.table([[[page.line("x")], [page.line("y")]]]))
        let box = page.tag("To Do", shape: 3)
        let table = page.table([
            [[bold], [page.line("a | b")]],
            [[page.line("one"), page.line("two")], [page.line("item", list: page.list(nil)), page.line("counted", list: page.list(0))]],
            [[page.line("check", tags: [OneNotePageBuilder.state(box)])], [inner]],
            [[]],
        ])
        page.outline([page.line("before"), page.line(table)])
        let (body, messages) = try await imported(page)
        #expect(body.contains("| **Name** | a \\| b |\n| --- | --- |\n| one<br>two | • item<br>1. counted |\n| ☐ check | x / y |\n|"))
        #expect(messages.contains { $0.contains("a list inside a table's cell") } && messages.contains { $0.contains("a table inside a table's cell") })
    }

    // MARK: Links

    @Test("Links to the web, to pages of the export by their identifier, to pages elsewhere, and to a file of the computer")
    func links() async throws {
        var other = OneNotePageBuilder(number: 2, title: "Other page")
        other.outline([other.line("there")])
        // The mark OneNote sets before the address is a character for a program's own use.
        let mark = String(Unicode.Scalar(UInt32(0xFDDF))!)
        func link(_ address: String, _ text: String) -> [OneNoteTestRun] {
            [OneNoteTestRun(mark + "HYPERLINK \"\(address)\"", [property(OneNoteProperty.hidden, .flag(true)), property(OneNoteProperty.hyperlink, .flag(true))]),
             .styled(text, OneNoteProperty.hyperlink)]
        }
        let identifier = OneNoteStoreWriter.text(of: other.identifierInLinks)
        var page = OneNotePageBuilder(number: 1, title: "Page")
        page.outline([
            page.line(page.paragraph([OneNoteTestRun("see ")] + link("https://example.org/a", "the site"))),
            page.line(page.paragraph(link("onenote:#Other&section-id={1}&page-id=\(identifier)&end&base-path=https://x", "over there"))),
            page.line(page.paragraph(link("onenote:#Other&page-id=\(identifier)&object-id={11111111-2222-3333-4444-555555555555}&1F", "Other page"))),
            page.line(page.paragraph(link("onenote:#Gone&page-id={00000000-0000-0000-0000-00000000000A}&end", "gone"))),
            page.line(page.paragraph(link("file:///C:/secret.txt", "a file"))),
            page.line("https://example.org/plain"),
        ])
        for form in OneNoteTestForm.allCases {
            try await importing(export([page, other], form)) { vault, result throws in
                let body = try vault.text("Import/S/Page.md")
                #expect(body.contains("see [the site](https://example.org/a)"))
                #expect(body.contains("[[Other page|over there]]") && body.contains("[[Other page]]"))
                #expect(body.contains("[gone](") && body.contains("a file") && !body.contains("secret.txt") && !body.contains("HYPERLINK"))
                #expect(body.contains("https://example.org/plain"))
                #expect(result.reports("a link to a paragraph leads to its page") && result.reports("still opens OneNote") && result.reports("leads nowhere outside"))
            }
        }
    }

    // MARK: Files

    @Test("Pictures, files and recordings beside the note, one that several lines show copied once, and one that is not there")
    func files() async throws {
        var page = OneNotePageBuilder(number: 1, title: "Page")
        let picture = page.picture(Self.png, [property(OneNoteProperty.imageAltText, .text("A red\nbox")), property(OneNoteProperty.richEditTextUnicode, .text("read by a machine"))])
        let named = page.picture(Array("GIF89a".utf8), [property(OneNoteProperty.imageFilename, .text("C:\\Pictures\\moving.gif")), property(OneNoteProperty.hyperlinkUrl, .text("https://example.org/"))])
        let file = page.attachedFile(Array("text".utf8), named: "list.txt")
        let sound = page.attachedFile([1, 2, 3], named: "Lecture.wma", [property(OneNoteProperty.recordMedia, .integer(1))])
        let missing = page.add(OneNoteKind.image, [])
        page.outline([page.line(picture), page.line(named), page.line(file), page.line(sound), page.line(missing)])
        for form in OneNoteTestForm.allCases {
            try await importing(export([page], form)) { vault, result throws in
                let body = try vault.text("Import/S/Page.md")
                #expect(body.contains("![[Picture.png|A red box]]") && body.contains("![[moving.gif]] ") && body.contains("https://example.org/"))
                #expect(body.contains("![[list.txt]]") && body.contains("![[Lecture.wma]]") && body.contains("_(not in the export: picture)_"))
                #expect(try vault.text("Import/S/Attachments/list.txt") == "text")
                #expect(vault.exists("Import/S/Attachments/Picture.png") && vault.exists("Import/S/Attachments/Lecture.wma"))
                #expect(!body.contains("read by a machine") && result.reports("the text OneNote had recognised in pictures"))
            }
        }
    }

    @Test("Two pictures of one file are one file")
    func sharedFile() async throws {
        var page = OneNotePageBuilder(number: 1, title: "Page")
        let container = page.add(OneNoteTestKind.pictureContainer, file: Self.png)
        let first = page.add(OneNoteKind.image, [property(OneNoteProperty.pictureContainer, .object(container))])
        let second = page.add(OneNoteKind.image, [property(OneNoteProperty.pictureContainer, .object(container))])
        page.items = [first, second]
        for form in OneNoteTestForm.allCases {
            try await importing(export([page], form)) { vault, _ throws in
                #expect(vault.filePaths().filter { $0.contains("Attachments") } == ["Import/S/Attachments/Picture.png"])
                #expect(try vault.text("Import/S/Page.md").contains("![[Picture.png]]\n\n![[Picture.png]]"))
            }
        }
    }

    @Test("A file in the folder beside the section (MS-ONESTORE 2.5.27), and one that is not in it")
    func filesBeside() async throws {
        var page = OneNotePageBuilder(number: 1, title: "Page")
        page.items = [page.picture(nil, fileName: "0001.onebin"), page.picture(nil, fileName: "0002.onebin")]
        let bytes = OneNoteSectionBuilder([page]).bytes(.store)
        try await importing(tree([(path: "Book/S.one", bytes: bytes), (path: "Book/S_onefiles/0001.onebin", bytes: Self.png), (path: "Book/other.txt", bytes: [1])])) { vault, result throws in
            #expect(vault.exists("Import/Book/S/Attachments/Picture.png"))
            #expect(try vault.text("Import/Book/S/Page.md").contains("(not in the export: picture)"))
            #expect(result.reports("1 file that no page of these sections shows (Book/other.txt)"))
        }
    }

    // MARK: Pages

    @Test("What lies on a page is written from the top to the bottom, then from the left")
    func readingOrder() async throws {
        var page = OneNotePageBuilder(number: 1, title: "Page")
        page.outline([page.line("last")], across: 0, down: 5)
        page.outline([page.line("second")], across: 4, down: 1)
        page.outline([page.line("first")], across: 1, down: 1)
        page.outline([page.line("nowhere")], across: .nan, down: -.infinity)
        let body = try await imported(page).body
        #expect(body.hasSuffix("nowhere\n\nfirst\n\nsecond\n\nlast\n"))
    }

    @Test("Subpages are in a folder named after their page, pages without a title get a name, equal titles a number")
    func subpages() async throws {
        func page(_ number: UInt64, _ title: String?, level: UInt32) -> OneNotePageBuilder {
            var page = OneNotePageBuilder(number: number, title: title)
            page.metadata.append(property(OneNoteProperty.pageLevel, .integer(level)))
            page.outline([page.line("text \(number)")])
            return page
        }
        let pages = [page(1, "Trip", level: 1), page(2, "Hotel", level: 2), page(3, "Room", level: 3), page(4, "Train", level: 2), page(5, nil, level: 1), page(6, "Trip", level: 900)]
        for form in OneNoteTestForm.allCases {
            try await importing(export(pages, form)) { vault, _ throws in
                let paths = vault.filePaths().filter { $0.hasPrefix("Import/S/") }
                #expect(paths == ["Import/S/Trip.md", "Import/S/Trip/Hotel.md", "Import/S/Trip/Hotel/Room.md", "Import/S/Trip/Train.md", "Import/S/Untitled.md", "Import/S/Untitled/Trip.md"].sorted())
            }
        }
    }

    @Test("Sections are in the folders of their groups, by their own names, and the tables of contents are reported once")
    func notebook() async throws {
        var section = OneNoteSectionBuilder([OneNotePageBuilder(number: 1, title: "Page")])
        section.displayName = "Plans: 2026"
        let second = OneNoteSectionBuilder([OneNotePageBuilder(number: 2, title: "Page")])
        let contents = OneNotePackageWriter.bytes(section.built(), schema: OneNotePackageWriter.tableOfContentsSchema)
        let export = tree([
            (path: "Book/Plans.one", bytes: section.bytes(.package)), (path: "Book/Group/Second.one", bytes: second.bytes(.store)),
            (path: "Book/Open Notebook.onetoc2", bytes: contents), (path: "Book/Group/Open Notebook.onetoc2", bytes: contents),
        ])
        #expect(await AppImporter.recognise(export) == .oneNote)
        try await importing(export) { vault, result throws in
            let notes = vault.filePaths().filter { $0.hasSuffix("Page.md") }
            #expect(notes.count == 2 && notes.contains("Import/Book/Group/Second/Page.md") && notes.contains { $0.hasPrefix("Import/Book/Plans") })
            #expect(result.reports("in 2 tables of contents (.onetoc2), were left out"))
        }
    }

    @Test("A notebook as a zip: its sections are copied to be read, and import the same")
    func zipped() async throws {
        var page = OneNotePageBuilder(number: 1, title: "Page")
        page.items = [page.picture(Self.png)]
        page.outline([page.line("text")], down: 1)
        var entries: [ZipBuilder.Entry] = []
        for (index, form) in OneNoteTestForm.allCases.enumerated() { entries.append(.stored("Book/S\(index).one", Data(OneNoteSectionBuilder([page]).bytes(form)))) }
        let source = MemoryRandomAccessSource([UInt8](ZipBuilder(entries: entries).data))
        let export = try await ExportFileTree.reading(pickedFiles: [source], named: ["Book.zip"], temporaryStorage: MemoryTemporaryStorage())
        #expect(await AppImporter.recognise(export) == .oneNote)
        try await importing(export) { vault, _ throws in
            for index in 0...1 {
                let folder = try #require(vault.filePaths().first { $0.hasSuffix("S\(index)/Page.md") }).dropLast(7)
                #expect(try vault.text(folder + "Page.md").contains("text"))
                #expect(vault.exists(folder + "Attachments/Picture.png") || vault.filePaths().contains { $0.hasPrefix(folder + "Attachments/") })
            }
        }
    }

    // MARK: Left out

    @Test("Pages in the recycle bin are counted, or imported into a folder of their own when asked for")
    func recycleBin() async throws {
        var deleted = OneNotePageBuilder(number: 2, title: "Deleted")
        deleted.metadata.append(property(OneNoteProperty.isDeletedGraphSpaceContent, .data([1])))
        let kept = OneNotePageBuilder(number: 1, title: "Kept"), old = OneNotePageBuilder(number: 3, title: "Old")
        let export = tree([(path: "Book/S.one", bytes: OneNoteSectionBuilder([kept, deleted]).bytes(.package)),
                           (path: "Book/OneNote_RecycleBin/OneNote_DeletedPages.one", bytes: OneNoteSectionBuilder([old]).bytes(.package))])
        try await importing(export) { vault, result throws in
            #expect(vault.exists("Import/Book/S/Kept.md") && !vault.filePaths().contains { $0.contains("Deleted") || $0.contains("Old") })
            #expect(result.reports("not imported: 2 pages in the notebook's recycle bin"))
        }
        try await importing(export, options: options(trash: true)) { vault, result throws in
            #expect(vault.exists("Import/Trash/Book/S/Deleted.md") && vault.exists("Import/Trash/Book/OneNote_DeletedPages/Old.md"))
            #expect(!result.reports("recycle bin"))
        }
    }

    @Test("Conflict pages and earlier versions are named in the report, and are not notes")
    func conflicts() async throws {
        let conflict = OneNoteIdentifier(guid: OneNoteGUID(first: 9, last: 9), number: 1)
        var page = OneNotePageBuilder(number: 1, title: "Page")
        page.manifestProperties = [property(OneNoteProperty.childGraphSpaceElementNodes, .spaces([conflict, conflict]))]
        page.metadata.append(property(OneNoteProperty.hasVersionPages, .flag(true)))
        var other = OneNotePageBuilder(number: 2, title: "Conflict")
        other.pageProperties = [property(OneNoteProperty.isConflictPage, .flag(true))]
        for form in OneNoteTestForm.allCases {
            try await importing(export([page, other], form)) { vault, result throws in
                #expect(vault.exists("Import/S/Page.md") && !vault.exists("Import/S/Conflict.md"))
                #expect(result.reports("2 conflict pages OneNote keeps of this page were not imported") && result.reports("is a conflict page"))
                #expect(result.reports("earlier versions of pages were not imported"))
            }
        }
    }

    @Test("A section protected with a password is named, beside one that is not, and nothing asks for the password", arguments: OneNoteTestForm.allCases)
    func protected(_ form: OneNoteTestForm) async throws {
        var secret = OneNoteSectionBuilder([OneNotePageBuilder(number: 1, title: "Secret")])
        secret.isEncrypted = true
        secret.pages[0].isEncrypted = true
        let open = OneNoteSectionBuilder([OneNotePageBuilder(number: 2, title: "Open")])
        try await importing(tree([(path: "Hidden.one", bytes: secret.bytes(form)), (path: "Open.one", bytes: open.bytes(form))])) { vault, result throws in
            #expect(vault.exists("Import/Open/Open.md") && !vault.filePaths().contains { $0.contains("Secret") || $0.contains("Hidden") })
            #expect(result.reports("the section “Hidden” is protected with a password"))
        }
    }

    @Test("Ink and other objects the document does not describe are named, wherever they are")
    func unknownObjects() async throws {
        var page = OneNotePageBuilder(number: 1, title: "Page")
        let ink = page.add(0x0006_0014), deep = page.add(0x0006_0099)
        page.items = [ink]
        page.outline([page.line(deep), page.line("text"), page.add(0x0006_0077)])
        let (body, messages) = try await imported(page)
        #expect(body.hasSuffix("text\n"))
        for kind in ["0x60014", "0x60099", "0x60077"] { #expect(messages.contains { $0.contains(kind) && $0.contains("ink") }, "\(kind)") }
    }

    @Test("A package for Windows, a table of contents alone and other files are refused with what to choose instead")
    func refused() async throws {
        let cabinet = Array("MSCF".utf8) + [UInt8](repeating: 0, count: 60)
        #expect(await AppImporter.recognise(tree([(path: "Book.onepkg", bytes: cabinet)])) == .oneNote)
        do {
            try await importing(tree([(path: "Book.onepkg", bytes: cabinet)])) { _, _ throws in }
            Issue.record("It was imported")
        } catch let AppImportError.unsupported(reason) {
            #expect(reason.contains(".onepkg") && reason.contains("Export"))
        }
        let contents = OneNotePackageWriter.bytes(OneNoteSectionBuilder().built(), schema: OneNotePackageWriter.tableOfContentsSchema)
        do {
            try await importing(tree([(path: "Open Notebook.onetoc2", bytes: contents)])) { _, _ throws in }
            Issue.record("It was imported")
        } catch let AppImportError.nothingToImport(_, hint) {
            #expect(hint.contains("table of contents"))
        }
        let page = OneNoteSectionBuilder([OneNotePageBuilder(number: 1, title: "Page")])
        try await importing(tree([(path: "S.one", bytes: page.bytes(.store)), (path: "Book.onepkg", bytes: cabinet), (path: "Old.one", bytes: Array("not one".utf8))])) { vault, result throws in
            #expect(vault.exists("Import/S/Page.md") && result.reports("Book.onepkg was not imported") && result.reports("Old.one is named as a file of OneNote but"))
        }
    }

    @Test("A section is recognised by its first bytes, also under another name, and a text named .one is none")
    func recognised() async throws {
        for form in OneNoteTestForm.allCases {
            let bytes = OneNoteSectionBuilder([OneNotePageBuilder(number: 1, title: "Page")]).bytes(form)
            #expect(await AppImporter.recognise(tree([(path: "Section", bytes: bytes)], pieceSize: 7)) == .oneNote)
        }
        #expect(await AppImporter.recognise(tree([(path: "a.one", bytes: Array("text".utf8))])) != .oneNote)
        #expect(ExportFormat(rawValue: "onenote") == .oneNote)
    }

    @Test("Progress counts the pages, and a cancelled import says so")
    func progress() async throws {
        let calls = Mutex<[Int]>([])
        var chosen = options()
        chosen.progress = { done, total in calls.withLock { $0.append(done * 10 + total) } }
        let pages = (1...3).map { OneNotePageBuilder(number: $0, title: "Page \($0)") }
        try await importing(export(pages), options: chosen) { _, _ throws in }
        #expect(calls.withLock { $0 } == [13, 23, 33])

        let export = export(pages)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            var wasCancelled = false
            try await importing(export) { _, result throws in wasCancelled = result.wasCancelled }
            return wasCancelled
        }
        #expect(try await task.value)
    }

    // MARK: Damaged and crafted

    /// A page with one of everything.
    private var everything: OneNoteSectionBuilder {
        var page = OneNotePageBuilder(number: 1, title: "Page")
        let toDo = page.tag("To Do", shape: 3), style = page.style("h1")
        page.outline([
            page.line("Heading", style: style), page.line("task", tags: [OneNotePageBuilder.state(toDo, isDone: true)]),
            page.line("number", list: page.list(0, restart: 4), children: [page.line("bullet", list: page.list(nil))]),
            page.line(page.table([[[page.line("a")], [page.line("b")]], [[page.line("c")]]])), page.line(page.attachedFile([1, 2, 3], named: "a.bin")),
        ])
        page.items.append(page.picture(Self.png))
        var second = OneNotePageBuilder(number: 2, title: "Second")
        second.outline([second.line("text")])
        return OneNoteSectionBuilder([page, second])
    }

    @Test("Sections cut short or with bytes changed anywhere end in a note, a report or a refusal", arguments: OneNoteTestForm.allCases)
    func damaged(_ form: OneNoteTestForm) async throws {
        let whole = everything.bytes(form)
        var generator = SeededGenerator(state: 11)
        for round in 0..<600 {
            var bytes = whole
            if round % 5 == 0 {
                bytes = Array(whole.prefix(Int.random(in: 0..<whole.count, using: &generator)))
            } else {
                for _ in 0...(round % 6) {
                    let value: UInt8 = round % 2 == 0 ? .random(in: 0...255, using: &generator) : 0xFF
                    bytes[Int.random(in: 64..<whole.count, using: &generator)] = value
                }
            }
            do {
                try await importing(tree([(path: "S.one", bytes: bytes)])) { vault, _ throws in
                    #expect(vault.filePaths().allSatisfy { $0.hasPrefix("Import/") || $0 == ".obsidian/types.json" })
                }
            } catch is AppImportError {
                // Refused with a reason.
            }
        }
    }

    @Test("Every byte of a small section set to the values that break numbers")
    func everyByte() async throws {
        for form in OneNoteTestForm.allCases {
            let whole = OneNoteSectionBuilder([OneNotePageBuilder(number: 1, title: "Page")]).bytes(form)
            // Blank stretches of a store hold nothing to change.
            for place in 64..<whole.count where whole[place] != 0 || place % 16 == 0 {
                for value: UInt8 in [0, 0x7F, 0x80, 0xFF] where whole[place] != value {
                    var bytes = whole
                    bytes[place] = value
                    guard var file = try? await OneNoteSectionFile.open(MemoryRandomAccessSource(bytes)) else { continue }
                    for space in [file.rootSpace, OneNotePageBuilder(number: 1).space] {
                        guard let space = try? await file.objectSpace(space) else { continue }
                        _ = try? await OneNotePageReader.page(in: space, metadata: OneNotePropertySet(), of: &file)
                    }
                }
            }
        }
    }

    @Test("Lines and tables that hold themselves, and lines deeper than any page has, end")
    func circles() async throws {
        var page = OneNotePageBuilder(number: 1, title: "Page")
        let first = page.line("first"), second = page.line("second")
        page.outline([first])
        page.laterRevisions = [[
            OneNoteTestObject(first, OneNoteKind.outlineElement, [property(OneNoteProperty.elementChildNodes, .objects([second, first]))]),
            OneNoteTestObject(second, OneNoteKind.outlineElement, [property(OneNoteProperty.elementChildNodes, .objects([first, second]))]),
        ]]
        var messages = try await imported(page).messages
        #expect(messages.contains { $0.contains("names twice") })

        var deep = OneNotePageBuilder(number: 1, title: "Page")
        var line = deep.line("bottom")
        for level in 0..<500 { line = deep.line("level \(level)", list: deep.list(nil), children: [line]) }
        deep.outline([line])
        messages = try await imported(deep).messages
        #expect(messages.contains { $0.contains("levels deep were left out") })
    }

    @Test("A table with one long row and many short ones does not fill the vault with empty cells")
    func unevenTable() async throws {
        var page = OneNotePageBuilder(number: 1, title: "Page")
        var rows: [[[OneNoteIdentifier]]] = [[[OneNoteIdentifier]](repeating: [], count: 2_000)]
        for _ in 0..<300 { rows.append([[]]) }
        rows.append([[page.line("text")]])
        page.outline([page.line(page.table(rows))])
        let (body, messages) = try await imported(page)
        #expect(body.utf8.count < 20_000 && body.contains("text"))
        #expect(messages.contains { $0.contains("rows of very different lengths") })
    }

    @Test("Pages that are not in the file, and a list that names one twice")
    func missingPages() async throws {
        let page = OneNotePageBuilder(number: 1, title: "Page")
        var section = OneNoteSectionBuilder([page])
        section.missingPages = [OneNotePageBuilder(number: 5).space, page.space]
        for form in OneNoteTestForm.allCases {
            try await importing(tree([(path: "S.one", bytes: section.bytes(form))])) { vault, result throws in
                #expect(vault.filePaths().filter { $0.hasPrefix("Import/S/") } == ["Import/S/Page.md"])
                #expect(result.reports("the page number 2 of the section “S” could not be read: it is not in the section's file"))
            }
        }
    }

    @Test("Pages changed thousands of times are read, their many small parts not mistaken for a crafted file")
    func manyRevisions() async throws {
        var pages: [OneNotePageBuilder] = []
        for number: UInt64 in 1...4 {
            var page = OneNotePageBuilder(number: number, title: "Page \(number)")
            let text = page.paragraph([OneNoteTestRun("first")])
            page.outline([page.line(text)])
            for change in 1...1_000 {
                page.laterRevisions.append([OneNoteTestObject(text, OneNoteKind.richText, [property(OneNoteProperty.richEditTextUnicode, .text("change \(change)"))])])
            }
            pages.append(page)
        }
        for form in OneNoteTestForm.allCases {
            try await importing(export(pages, form)) { vault, _ throws in
                for number in 1...4 { #expect(try vault.text("Import/S/Page \(number).md").hasSuffix("change 1000\n")) }
            }
        }
    }

    @Test("Numbers larger than the file: counts of nodes, references, properties and files")
    func hugeNumbers() async throws {
        // A property set that says it has more of everything than there are bytes.
        func resolve(_ references: [UInt32]) -> [OneNoteIdentifier] { references.map { OneNoteIdentifier(guid: .zero, number: $0) } }
        let sets = ["FF FF FF 80", "00 00 00 80 FF FF", "00 00 00 80 01 00 01 00 00 1C FF FF FF FF", "00 00 00 80 01 00 01 00 00 24 FF FF FF FF",
                    "00 00 00 80 01 00 01 00 00 40 FF FF FF FF 00 00 00 44", "00 00 00 00 FF FF FF 40", "00 00 00 80 01 00 01 00 00 34 FF FF FF FF"]
        for text in sets {
            #expect(throws: ReportedError.self) { try OneNoteObjectData.properties(in: hexadecimalBytes(text), objects: resolve, spaces: resolve) }
        }
        // Sets inside each other without an end.
        var nested = hexadecimalBytes("00 00 00 80")
        for _ in 0..<5_000 { nested.append(contentsOf: hexadecimalBytes("01 00 01 00 00 44")) }
        #expect(throws: ReportedError.self) { try OneNoteObjectData.properties(in: nested, objects: resolve, spaces: resolve) }
        // Identifiers and cells more than there are bytes.
        for bytes in [[0x80, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF], [0xFE, 0xFF, 1]] as [[UInt8]] {
            #expect(throws: ReportedError.self) { try OneNotePackage.properties(in: bytes) }
        }
    }

    @Test("Many pages that share the same bytes stop before the file is read over and over")
    func sharedBytes() async throws {
        // A source of eight megabytes may be read sixteen times in all.
        var source = OneNoteSource(MemoryRandomAccessSource([UInt8](repeating: 0, count: 1 << 23)))
        var reads = 0
        do {
            while reads < 100 {
                _ = try await source.bytes(OneNoteRange(offset: 0, count: 1 << 23))
                reads += 1
            }
        } catch let error as ReportedError {
            #expect(ImportReport.text(describing: error).contains("lie over each other"))
        }
        #expect(reads == 16)
        await #expect(throws: ReportedError.self) { try await source.bytes(OneNoteRange(offset: .max, count: 2)) }
    }
}
