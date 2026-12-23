/**
 * File: FixtureImportTests.swift
 * ------------------------------
 * Layer: Tests
 * Description: Imports the committed export of each note app and compares the vault with the one expected of it, file by
 *              file.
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

@Suite("Each app's export imports as the expected vault")
struct FixtureImportTests {
    @Test("Folder exports", arguments: [
        ("Evernote", ExportFormat.evernote), ("TextBundle", .textBundle), ("GoogleKeep", .googleKeep), ("Roam", .roam), ("Logseq", .logseq),
        ("MarkdownFolder", .markdown), ("HTMLFiles", .html), ("CSV", .csv), ("Tomboy", .tomboy), ("AppleJournal", .appleJournal),
    ])
    func folderExports(name: String, format: ExportFormat) async throws {
        try await compareFixture(name, tree: try fixtureTree(name), format: format)
    }

    @Test("The same exports as a zip import as the same notes", arguments: ["Evernote", "TextBundle", "GoogleKeep", "Roam", "Logseq", "MarkdownFolder", "Tomboy", "AppleJournal"])
    func zippedExports(name: String) async throws {
        let folder = fixturesFolder.appendingPathComponent(name).appendingPathComponent("export")
        let entries = try relativeFilePaths(under: folder).map { ZipBuilder.Entry.stored($0, try Data(contentsOf: folder.appendingPathComponent($0))) }
        let source = MemoryRandomAccessSource([UInt8](ZipBuilder(entries: entries).data))
        let zipped = try await ExportFileTree.reading(pickedFiles: [source], named: ["export.zip"], temporaryStorage: MemoryTemporaryStorage())
        var folderNotes: [String: String] = [:]
        try await importing(try fixtureTree(name)) { vault, _ throws in
            for path in vault.filePaths() where !path.hasSuffix("report.md") { folderNotes[path] = try? vault.text(path) }
        }
        try await importing(zipped) { vault, _ throws in
            let paths = vault.filePaths().filter { !$0.hasSuffix("report.md") }
            #expect(paths == folderNotes.keys.sorted() || Set(paths).isSuperset(of: folderNotes.keys))
            for path in paths { #expect((try? vault.text(path)) == folderNotes[path], "\(path)") }
        }
    }
}
