/**
 * File: ExportRecognitionTests.swift
 * ----------------------------------
 * Layer: Tests
 * Description: Whose export a set of files is, told from their names and first bytes, and the exports that are refused
 *              with a reason.
 *
 * Authors: Bahey Shalash
 * Version: 0.2
 * Date: 23/12/2026
 */

import ImporterCore
import ImporterFileSystem
import ImporterTestSupport
@testable import NoteAppImport
import Testing

@Suite("Recognition of an export's format")
struct ExportRecognitionTests {
    static let cases: [(files: [(path: String, text: String)], format: ExportFormat?)] = [
        ([("Notebook.enex", "<en-export>")], .evernote),
        ([("Backup.bear2bk", "PK")], .textBundle),
        ([("Notes/One.textbundle/text.md", "x"), ("Notes/One.textbundle/info.json", "{}")], .textBundle),
        ([("Export/Page 3f2a9c4e1b7d4e0f8a6b5c4d3e2f1a0b.html", "<html>")], .notion),
        ([("Export/Page 3f2a9c4e1b7d4e0f8a6b5c4d3e2f1a0b.md", "# Page")], .notionMarkdown),
        ([("Page.html", "<article class=\"page sans\"><div class=\"page-body\">")], .notion),
        ([("Takeout/Keep/a.json", "{\"textContent\":\"x\",\"isTrashed\":false}"), ("Takeout/Keep/a.html", "<html>")], .googleKeep),
        ([("graph.json", " [{\"title\":\"A\",\"children\":[]}]")], .roam),
        ([("g/logseq/config.edn", "{}"), ("g/pages/a.md", "- x")], .logseq),
        ([("journals/2024_01_01.md", "- x"), ("pages/a.md", "- x")], .logseq),
        ([("AppleJournalEntries/index.html", ""), ("AppleJournalEntries/Entries/a.html", "")], .appleJournal),
        ([("group.com.apple.notes/NoteStore.sqlite", "SQLite format 3"), ("group.com.apple.notes/Accounts/A/Media/B/Old.enex", "<en-export>")], .appleNotes),
        ([("a.note", "<?xml version=\"1.0\"?><note version=\"0.3\">")], .tomboy),
        ([("a.sdocx", "PK")], .samsungNotes),
        ([("Vault/a.md", "x"), ("Vault/b.csv", "a,b")], .markdown),
        ([("a.html", "<p>x"), ("b.csv", "a,b")], .html),
        ([("b.csv", "a,b")], .csv),
        ([("settings.json", "{\"a\":1}")], nil),
        ([("a.bin", "x")], nil),
        ([], nil),
    ]

    @Test("From names and first bytes", arguments: 0..<20)
    func recognition(index: Int) async {
        let (files, format) = ExportRecognitionTests.cases[index]
        #expect(await AppImporter.recognise(tree(files)) == format)
    }

    @Test("What cannot be imported says why and what to choose instead")
    func refusals() async throws {
        await #expect(throws: AppImportError.notRecognised) { try await importing(tree([("a.bin", "x")])) { _, _ throws in } }
        for (file, word) in [("a.sdocx", "Samsung"), ("P 3f2a9c4e1b7d4e0f8a6b5c4d3e2f1a0b.md", "HTML")] {
            do {
                try await importing(tree([(file, "PK")])) { _, _ throws in }
                Issue.record("\(file) was imported")
            } catch let AppImportError.unsupported(reason) {
                #expect(reason.contains(word))
            }
        }
        for format in ExportFormat.allCases where ![.notion, .notionMarkdown, .samsungNotes].contains(format) {
            await #expect(throws: AppImportError.self) { try await importing(tree([("a.bin", "x")]), as: format) { _, _ throws in } }
        }
    }

    @Test("Notion's export goes to Notion's importer")
    func notion() async throws {
        let source = try FileRandomAccessSource(url: fixturesFolder.appendingPathComponent("Notion/notion-testspace.zip"))
        let export = try await ExportFileTree.reading(pickedFiles: [source], named: ["notion-testspace.zip"], temporaryStorage: MemoryTemporaryStorage())
        #expect(await AppImporter.recognise(export) == .notion)
        let (counts, continuation) = AsyncStream.makeStream(of: [Int].self)
        var options = options()
        options.progress = { done, total in continuation.yield([done, total]) }
        try await importing(export, options: options) { _, result throws in
            #expect(result.report.writtenCount(of: .note) == 4)
            #expect(!result.wasCancelled)
        }
        continuation.finish()
        var last: [Int] = []
        for await count in counts { last = count }
        #expect(last.count == 2 && last[0] > 0 && last[0] == last[1], "The host hears of each page: \(last)")
    }

    @Test("What a file chooser gives: a folder, a TextBundle alone, several bundles, and a file beside a folder")
    func pickedOnDisk() async throws {
        func picked(_ paths: [String]) async throws -> ExportFileTree {
            try await ExportFileTree.reading(picked: paths.map(fixturesFolder.appendingPathComponent), temporaryStorage: MemoryTemporaryStorage())
        }
        let bundles = "TextBundle/export"
        #expect(await AppImporter.recognise(try picked(["Logseq/export"])) == .logseq)
        let one = try await picked(["\(bundles)/Draft.textbundle"])
        #expect(await AppImporter.recognise(one) == .textBundle)
        try await importing(one) { vault, _ throws in #expect(vault.exists("Import/Draft.md")) }
        let two = try await picked(["\(bundles)/Draft.textbundle", "\(bundles)/Packing list.textbundle"])
        try await importing(two) { vault, _ throws in #expect(vault.exists("Import/Draft.md") && vault.exists("Import/Packing list.md")) }
        let mixed = try await picked(["MarkdownFolder/export/Notes", "Evernote/export/Garden.enex"])
        #expect(mixed.files.contains { $0.path == "Garden.enex" } && mixed.files.contains { $0.path == "Notes/Start.md" })
    }
}
