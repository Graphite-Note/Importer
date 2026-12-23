/**
 * File: main.swift
 * ----------------
 * Layer: Command
 * Description: The `importer` command, for manual runs and checks on real exports: imports a note app's export (a zip,
 *              several parts, single files or an unpacked folder) into a vault folder on disk, in the format named or
 *              the one recognised, and prints the report.
 *
 * Authors: Bahey Shalash
 * Version: 0.3
 * Date: 23/12/2026
 */

import Foundation
import ImporterCore
import ImporterFileSystem
import NoteAppImport
import NotionImport

let usage = """
    Usage: importer <format> <export file or folder> [more files…] --vault <vault folder> [--into <folder in vault>] [--trash]
           importer recognise <export file or folder> [more files…]

    Formats: auto (the export's own, told from its files), \(ExportFormat.allCases.map(\.rawValue).joined(separator: ", ")).

    Imports the export into the vault, in the folder named by --into (the app's name when not given), and prints the
    import report. Nothing already in the vault is replaced. --trash imports the notes in the app's trash too.
    """

func stop(with message: String, status: Int32) -> Never {
    print(message)
    exit(status)
}

var arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first, ["auto", "recognise"].contains(command) || ExportFormat(rawValue: command) != nil else {
    stop(with: usage, status: 2)
}
arguments.removeFirst()
var sources: [String] = []
var vault: String?
var into: String?
var importsTrash = false
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    switch argument {
    case "--vault": vault = arguments.isEmpty ? nil : arguments.removeFirst()
    case "--into": into = arguments.isEmpty ? into : arguments.removeFirst()
    case "--trash": importsTrash = true
    default: sources.append(argument)
    }
}
guard !sources.isEmpty, command == "recognise" || vault != nil else { stop(with: usage, status: 2) }

let temporaryFolder = FileManager.default.temporaryDirectory.appendingPathComponent("importer-\(UUID().uuidString)")
do {
    let storage = try FolderTemporaryStorage(folder: temporaryFolder)
    defer { try? FileManager.default.removeItem(at: temporaryFolder) }
    let names = sources.map { URL(fileURLWithPath: $0).lastPathComponent }
    let tree = try await ExportFileTree.reading(picked: sources.map { URL(fileURLWithPath: $0) }, temporaryStorage: storage)
    var recognised = ExportFormat(rawValue: command)
    if recognised == nil { recognised = await AppImporter.recognise(tree) }
    guard let format = recognised else { throw AppImportError.notRecognised }
    if command == "recognise" {
        print(format.rawValue)
    } else if let vault {
        guard let folder = VaultPath(components: (into ?? format.displayName).split(separator: "/").map(String.init)) else {
            throw AppImportError.unsupported("--into must name a folder inside the vault.")
        }
        let today = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        let options = AppImportOptions(destinationFolder: folder, exportName: names.joined(separator: ", "), importDate: today,
                                       importsTrashedNotes: importsTrash,
                                       secondsAheadOfUTC: { TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval($0))) })
        let result = try await AppImporter.importExport(tree, as: format, into: FolderImportDestination(vaultFolder: URL(fileURLWithPath: vault)),
                                                        options: options, temporaryStorage: storage,
                                                        exportYear: Calendar(identifier: .gregorian).component(.year, from: Date()))
        print(result.report.markdown)
    }
} catch let refusal as NotionImportError {
    try? FileManager.default.removeItem(at: temporaryFolder)
    stop(with: refusal.description, status: 1) // The plugin says the same words, which the tests compare.
} catch let refusal as AppImportError {
    try? FileManager.default.removeItem(at: temporaryFolder)
    stop(with: refusal.description, status: 1)
} catch {
    try? FileManager.default.removeItem(at: temporaryFolder)
    stop(with: "The import failed: \(ImportReport.text(describing: error))", status: 1)
}
