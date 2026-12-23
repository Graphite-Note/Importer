/**
 * File: AppImportTestSupport.swift
 * --------------------------------
 * Layer: Tests
 * Description: What the tests of the note apps' importers share: an export made of texts, an import into a temporary
 *              vault, and the comparison of a fixture's import with the vault expected of it.
 *
 * Authors: Bahey Shalash
 * Version: 0.2
 * Date: 23/12/2026
 */

import Foundation
import ImporterCore
import ImporterFileSystem
import ImporterTestSupport
@testable import NoteAppImport
import Testing

/// An export whose files are given as their bytes, in pieces of a size a test chooses.
func tree(_ files: [(path: String, bytes: [UInt8])], pieceSize: Int = 65_536) -> ExportFileTree {
    ExportFileTree(files: files.map { path, bytes in
        ExportFile(pathComponents: path.split(separator: "/").map(String.init), size: UInt64(bytes.count), origin: path) {
            PieceReader(bytes: bytes, pieceSize: pieceSize)
        }
    }, skippedEntries: [])
}

/// An export whose files are given as text.
func tree(_ files: [(path: String, text: String)], pieceSize: Int = 65_536) -> ExportFileTree {
    tree(files.map { ($0.path, Array($0.text.utf8)) }, pieceSize: pieceSize)
}

struct PieceReader: ExportFileReading {
    let bytes: [UInt8]
    let pieceSize: Int
    private var position = 0

    init(bytes: [UInt8], pieceSize: Int) {
        self.bytes = bytes
        self.pieceSize = pieceSize
    }

    mutating func read() async throws -> [UInt8]? {
        guard position < bytes.count else { return nil }
        let end = min(bytes.count, position + pieceSize)
        defer { position = end }
        return Array(bytes[position..<end])
    }
}

func options(into folder: String = "Import", trash: Bool = false, secondsAhead: Int? = nil) -> AppImportOptions {
    var options = AppImportOptions(destinationFolder: VaultPath(components: folder.split(separator: "/").map(String.init))!, exportName: "the test export",
                                   importDate: "2026-12-22", importsTrashedNotes: trash)
    if let secondsAhead { options.secondsAheadOfUTC = { _ in secondsAhead } }
    return options
}

/// The vault an import of `tree` writes, removed after `check`.
func importing(_ tree: ExportFileTree, as format: ExportFormat? = nil, options: AppImportOptions = options(),
               check: (TemporaryVault, AppImportResult) throws -> Void) async throws {
    let vault = try TemporaryVault()
    defer { vault.remove() }
    let result = try await AppImporter.importExport(tree, as: format, into: FolderImportDestination(vaultFolder: vault.folder), options: options,
                                                    temporaryStorage: MemoryTemporaryStorage(), exportYear: 2026)
    #expect(vault.exists(result.reportPath.description))
    try check(vault, result)
}

extension AppImportResult {
    /// The report's messages, for tests that look for one.
    func reports(_ text: String) -> Bool {
        report.findings.contains { $0.message.contains(text) }
    }
}

/// Imports the fixture `name` and compares the vault with the one in its `expected` folder, file by file.
func compareFixture(_ name: String, tree: ExportFileTree, format: ExportFormat, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    #expect(await AppImporter.recognise(tree) == format, sourceLocation: sourceLocation)
    try await importing(tree, options: options(into: name, secondsAhead: 3_600)) { vault, _ throws in
        try compareWithExpected(vault, of: name, sourceLocation: sourceLocation)
    }
}

/// Compares `vault` with the folder `expected` of the fixture `name`, file by file.
func compareWithExpected(_ vault: TemporaryVault, of name: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
    let expected = fixturesFolder.appendingPathComponent(name).appendingPathComponent("expected")
    if isRecordingExpectedFiles {
        try? FileManager.default.removeItem(at: expected)
        for path in vault.filePaths() {
            let target = expected.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: vault.folder.appendingPathComponent(path), to: target)
        }
    }
    #expect(vault.filePaths() == relativeFilePaths(under: expected), sourceLocation: sourceLocation)
    for path in relativeFilePaths(under: expected) where vault.exists(path) {
        let written = try Data(contentsOf: vault.folder.appendingPathComponent(path))
        let wanted = try Data(contentsOf: expected.appendingPathComponent(path))
        guard written != wanted else { continue }
        let differences = lineDifferences(from: String(decoding: wanted, as: UTF8.self), to: String(decoding: written, as: UTF8.self))
        Issue.record("\(path) differs:\n\(differences)", sourceLocation: sourceLocation)
    }
}

/// The files of the fixture `name`, its folder `export`.
func fixtureTree(_ name: String) throws -> ExportFileTree {
    try ExportFileTree.reading(folder: fixturesFolder.appendingPathComponent(name).appendingPathComponent("export"))
}
