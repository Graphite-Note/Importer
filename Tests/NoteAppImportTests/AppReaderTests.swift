/**
 * File: AppReaderTests.swift
 * --------------------------
 * Layer: Tests
 * Description: Details of each app's reader that its fixture does not show: forms a format is met in, links between
 *              notes that share a name, trash, times, column kinds and unusual Markdown.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import Foundation
import ImporterCore
import ImporterFileSystem
import ImporterTestSupport
@testable import NoteAppImport
import Testing

@Suite("The readers of the note apps' exports")
struct AppReaderTests {
    // MARK: Evernote

    @Test("Evernote: two notes of one name, links by title, a note cut short, and times in UTC")
    func evernote() async throws {
        let first = "<en-export><note><title>Same</title><created>20240305T230000Z</created><content><![CDATA[<en-note><div>1 <a href=\"evernote:///view/1/s1/a/a/\">Other</a></div></en-note>]]></content></note>"
            + "<note><title>Same</title><content><![CDATA[<en-note>2</en-note>]]></content></note></en-export>"
        let second = "<en-export><note><title>Other</title><content><![CDATA[<en-note>3</en-note>]]></content></note><note><title>Cut</title><content><![CDATA[<en-note><div>half"
        try await importing(tree([("A.enex", first), ("B.enex", second)], pieceSize: 5)) { vault, result throws in
            #expect(try vault.text("Import/A/Same.md").contains("1 [[Other]]"))
            #expect(vault.exists("Import/A/Same 2.md"))
            #expect(try vault.text("Import/A/Same.md").contains("2024-03-05T23:00:00"))
            #expect(result.reports("UTC"))
            #expect(result.report.findings.contains { $0.severity == .failed })
        }
    }

    @Test("Evernote: a file larger than the pieces it is read in is whole, and written once for two notes' places")
    func evernoteResource() async throws {
        let bytes = (0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) }
        let hash = MD5.hexadecimal(of: bytes)
        let resource = "<resource><data encoding=\"base64\">\(Data(bytes).base64EncodedString(options: .lineLength76Characters))</data><mime>image/png</mime></resource>"
        let text = "<en-export><note><title>Pictures</title><content><![CDATA[<en-note><en-media hash=\"\(hash)\" type=\"image/png\"/><div><en-media hash=\"\(hash)\" type=\"image/png\"/></div></en-note>]]></content>\(resource)\(resource)</note></en-export>"
        try await importing(tree([("A.enex", text)], pieceSize: 4_001)) { vault, result throws in
            #expect(result.report.writtenCount(of: .attachment) == 1)
            let written = vault.filePaths().filter { $0.contains("Attachments/") }
            #expect(written.count == 1)
            #expect(try Data(contentsOf: vault.folder.appendingPathComponent(written[0])) == Data(bytes))
        }
    }

    // MARK: TextBundle

    @Test("Bear: a trashed note is imported when asked for, an encrypted one never, and dates come in several forms")
    func bear() async throws {
        func info(_ values: String) -> String { "{\"net.shinyfrog.bear\":{\(values)}}" }
        let files: [(path: String, text: String)] = [
            ("a.textbundle/text.md", "# A\nx"), ("a.textbundle/info.json", info("\"trashed\":true,\"creationDate\":731000000")),
            ("b.textbundle/text.md", "# B\nx"), ("b.textbundle/info.json", info("\"encrypted\":1")),
            ("c.textbundle/text.txt", "No heading"), ("c.textbundle/info.json", "{broken"), ("d.textbundle/info.json", "{}"),
        ]
        try await importing(tree(files), options: options(trash: true)) { vault, result throws in
            #expect(try vault.text("Import/Trash/A.md").contains("created: 2024-03-01T15:33:20"))
            #expect(!vault.exists("Import/B.md"))
            #expect(result.reports("encrypted") && result.reports("info.json could not be read") && result.reports("holds no text"))
            #expect(try vault.text("Import/c.md") == "No heading\n")
        }
    }

    @Test("Bear: its tags, highlights and underlines, and what only looks like them", arguments: [
        ("#one two# end", "#one-two end"), ("#one two", "#one two"), ("# Heading #1", "# Heading #1"), ("#a/b c#.", "#a/b-c."), ("x#one two#", "x#one two#"),
        ("::a:: b", "==a== b"), ("std::vector", "std::vector"), ("==🔵sea==", "<mark style=\"background:"), ("~a~ ~~b~~ ~ c ~", "<u>a</u> ~~b~~ ~ c ~"),
        ("`::a::` \\::b", "`::a::` \\::b"), ("[x](https://a.example/::b::)", "[x](https://a.example/::b::)"),
    ])
    func bearMarkdown(written: String, expected: String) {
        var dialect = BearMarkdown()
        let result = MarkdownRewriter.rewrite(written, with: &dialect)
        #expect(expected.hasSuffix("background:") ? result.hasPrefix(expected) : result == expected)
    }

    // MARK: Outlines

    @Test("Days written as Roam, Logseq and files write them", arguments: [
        ("January 5th, 2023", "2023-01-05"), ("Jan 1st, 2023", "2023-01-01"), ("2023_01_05", "2023-01-05"), ("2023/01/05", "2023-01-05"), ("2023-02-30", nil),
        ("Janitor 5th, 2023", nil), ("January 5ty, 2023", nil), ("Notes", nil),
    ] as [(String, String?)])
    func dayTitles(title: String, day: String?) {
        #expect(DailyNoteTitle.date(ofTitle: title) == day)
    }

    @Test("A property's line, and lines that only hold two colons")
    func outlineProperties() {
        #expect(OutlineProperty.read("due:: soon", allowsSpaces: false)?.value == "soon")
        #expect(OutlineProperty.read("due date:: soon", allowsSpaces: false)?.value == nil)
        #expect(OutlineProperty.read("due date:: soon", allowsSpaces: true)?.name == "due date")
        #expect(OutlineProperty.read("std::vector", allowsSpaces: false)?.value == nil)
        #expect(OutlineProperty.read("`a:: b`", allowsSpaces: true)?.value == nil)
        #expect(OutlineProperty.value("0041") == .text("0041"))
        #expect(OutlineProperty.value("41") == .number("41"))
        #expect(OutlineProperty.value("[[a]], [[b]]") == .list(["[[a]]", "[[b]]"]))
        #expect(OutlineReferences.names(in: "#a #[[b c]], d") == ["a", "b c", "d"])
        #expect(OutlineReferences.names(in: "one two, three") == ["one two", "three"])
    }

    @Test("Logseq: time stamps with repeats", arguments: [
        ("<2024-04-01 Mon>", "2024-04-01", nil, false), ("<2024-04-01 Mon .+2w>", "2024-04-01", "every 2 weeks when done", false),
        ("<2024-04-01 Mon 10:00 ++1d>", "2024-04-01", "every day", true), ("<2024-04-01 Mon +3h>", "2024-04-01", nil, true),
    ] as [(String, String, String?, Bool)])
    func logseqStamps(text: String, day: String, rule: String?, losesSomething: Bool) throws {
        let stamp = try #require(LogseqMarkdown.stamp(text))
        #expect(stamp.day == day && stamp.rule == rule && stamp.losesSomething == losesSomething)
    }

    @Test("Logseq: a page of ordinary Markdown keeps its headings and paragraphs, and older file names their slashes")
    func logseqPlainPage() async throws {
        let files: [(path: String, text: String)] = [
            ("graph/logseq/config.edn", "{}"), ("graph/pages/a%2Fb.md", "# Title\n\nA paragraph\nof two lines.\n\n- one\n    - two\n\nAfter.\n"),
            ("graph/pages/b.md", "- [[a/b]] and #a/b\n"),
        ]
        try await importing(tree(files)) { vault, _ throws in
            #expect(try vault.text("Import/a/b.md") == "# Title\n\nA paragraph\nof two lines.\n\n- one\n    - two\n\nAfter.\n")
            #expect(try vault.text("Import/b.md") == "- [[Import/a/b|a/b]] and #a/b\n")
        }
    }

    @Test("Roam: code blocks whose fence shares a line get lines of their own", arguments: [
        ("```js\na```", "```js\na\n```"), ("Look:```js\na\n```after", "Look:\n```js\na\n```\nafter"), ("no fence", "no fence"), ("open ```js\na", "open ```js\na"),
    ])
    func roamFences(written: String, expected: String) {
        #expect(RoamImporter.withWholeFences(written) == expected)
    }

    // MARK: Files

    @Test("CSV: the kind of a column from its values")
    func columnKinds() {
        func kind(_ values: [String], _ name: String = "x", comma: Bool = false) -> CSVFolderWriter.ColumnKind {
            CSVFolderWriter.kind(ofColumn: name, values: values, mayHaveDecimalComma: comma)
        }
        #expect(kind(["1", "2.5", "-3", ""]) == .number(hasDecimalComma: false))
        #expect(kind(["1,5", "2"], comma: true) == .number(hasDecimalComma: true))
        #expect(kind(["1,5", "2"]) == .text)
        #expect(kind(["01", "2"]) == .text)
        #expect(kind(["yes", "No"]) == .checkbox)
        #expect(kind(["2024-03-05", "2024-03-05 10:00"]) == .isoDate)
        #expect(kind(["31/01/2024", "1/2/2024"]) == .numericDate(dayFirst: true))
        #expect(kind(["01/31/2024", "1/2/2024"]) == .numericDate(dayFirst: false))
        #expect(kind(["1/2/2024"]) == .text)
        #expect(kind(["99/99/2024"]) == .text)
        #expect(kind(["", ""]) == .text)
        #expect(kind(["a"], "Tags") == .tags)
        #expect(CSVFolderWriter.columnNames(["a", "", "A", " b\nc "], width: 5) == ["a", "Column 2", "A 2", "b c", "Column 5"])
    }

    @Test("Markdown: links stay as written unless the import breaks them")
    func markdownLinks() async throws {
        let files: [(path: String, text: String)] = [
            ("V/a.md", "[b](sub/b.md) [[b]] [[sub/b|x]] [m](mailto:a@example.com) [h](#here) <img src=\"p.png\"> [c](sub/c%3F.md)"), ("V/sub/b.md", "[a](../a.md)"), ("V/sub/c?.md", "c"),
        ]
        try await importing(tree(files)) { vault, _ throws in
            #expect(try vault.text("Import/a.md") == "[b](sub/b.md) [[b]] [[b|x]] [m](mailto:a@example.com) [h](#here) <img src=\"p.png\"> [[c]]\n")
            #expect(try vault.text("Import/sub/b.md") == "[a](../a.md)\n")
            #expect(try vault.text("Import/sub/c.md").contains("title: c?"))
        }
    }

    @Test("Markdown: links that name the folder around the whole export lead to its files")
    func linksFromAroundTheExport() async throws {
        let files: [(path: String, text: String)] = [("Vault/Notes/a.md", "[[Notes/b|x]] [y](/Notes/b.md) [z](b.md)"), ("Vault/Notes/b.md", "b")]
        try await importing(tree(files)) { vault, _ throws in
            #expect(try vault.text("Import/a.md") == "[[b|x]] [[b|y]] [z](b.md)\n")
        }
    }

    @Test("An outline's items keep the indent of the code in them, and lose the empty ones at their end")
    func outlineWriter() {
        let code = OutlineItem(text: "```\nif a:\n  b\n```", isNumbered: true, children: [OutlineItem(text: "child"), OutlineItem(text: "")])
        #expect(OutlineWriter.markdown(for: [code, OutlineItem(text: ""), OutlineItem(text: "last"), OutlineItem(text: "")])
            == "1. ```\n   if a:\n     b\n   ```\n    - child\n- \u{A0}\n- last\n")
    }

    @Test("Paths written in notes", arguments: [
        ("../a.png", ["x"], "a.png"), ("a%20b.png#c", ["x"], "x/a b.png"), ("/a.png", ["x"], "a.png"), ("../../a.png", ["x"], nil), ("https://a.example/b", ["x"], nil), ("", ["x"], nil),
    ] as [(String, [String], String?)])
    func paths(address: String, folder: [String], expected: String?) {
        #expect(ExportPaths.resolved(address, from: folder)?.joined(separator: "/") == expected)
    }

    @Test("Apple Journal: the day in a page's header")
    func journalDays() {
        #expect(AppleJournalImporter.day(in: "Tuesday, March 5, 2024") == "2024-03-05")
        #expect(AppleJournalImporter.day(in: "mercredi 6 mars 2024") == nil)
        #expect(AppleJournalImporter.day(in: "") == nil)
    }

    @Test("An import that is cancelled leaves a report that says so")
    func cancellation() async throws {
        let vault = try TemporaryVault()
        defer { vault.remove() }
        let files = (0..<50).map { (path: "Keep/\($0).json", text: "{\"title\":\"N\($0)\",\"textContent\":\"x\"}") }
        let folder = vault.folder
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await AppImporter.importExport(tree(files), as: .googleKeep, into: FolderImportDestination(vaultFolder: folder), options: options(),
                                                      temporaryStorage: MemoryTemporaryStorage(), exportYear: 2026)
        }
        let result = try await task.value
        #expect(result.wasCancelled && result.reports("stopped before its end"))
    }

    @Test("Importing twice replaces nothing")
    func importingTwice() async throws {
        let vault = try TemporaryVault()
        defer { vault.remove() }
        for _ in 0..<2 {
            _ = try await AppImporter.importExport(tree([("a.md", "x"), ("p.png", "y")]), into: FolderImportDestination(vaultFolder: vault.folder), options: options(),
                                                   temporaryStorage: MemoryTemporaryStorage(), exportYear: 2026)
        }
        #expect(vault.filePaths().filter { !$0.hasPrefix(".") } == ["Import/Markdown import report 2.md", "Import/Markdown import report.md", "Import/a 2.md", "Import/a.md", "Import/p 2.png", "Import/p.png"])
    }
}
