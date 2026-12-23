/**
 * File: AppleNotesFiles.swift
 * ---------------------------
 * Layer: Note apps
 * Description: The pictures and files beside the database of Apple's Notes: the file of an attachment, the picture Notes
 *              keeps of a drawing or a scan, and its small previews, found by their identifiers.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore

/// The files in the folder of Notes, by the identifier of what they belong to.
///
/// Notes keeps them in `Accounts/<account>/Media/<identifier>/<file>`, `FallbackImages/<identifier>.jpg` and
/// `Previews/<identifier>-<scale>-<width>x<height>-<appearance>.png`. Since macOS 14 a folder named by a generation is
/// between the identifier and the file (`Media/<identifier>/1_<generation>/<file>`), and scans have `FallbackPDFs`. Only
/// the names after those folders are relied on, so that another folder in between does not hide a file.
struct AppleNotesFiles {
    enum Kind: String, CaseIterable {
        case media, fallbackImages = "fallbackimages", fallbackDocuments = "fallbackpdfs", previews
    }

    private struct Found {
        var file: ExportFile
        /// The names between the identifier and the file.
        var folders: [String]
    }

    private var files: [Kind: [String: [Found]]] = [:]
    /// The paths of the attachments' own files.
    private(set) var mediaPaths: Set<String> = []

    /// The files of `tree` below `folder`, the one the database is in.
    init(_ tree: ExportFileTree, below folder: [String]) {
        for file in tree.files where file.pathComponents.count > folder.count + 2 && file.pathComponents.starts(with: folder) {
            let names = file.pathComponents.dropFirst(folder.count)
            guard !ExportFileTree.isMacOSMetadata(Array(names)) else { continue }
            for (index, name) in zip(names.indices, names) {
                guard let kind = Kind(rawValue: name.lowercased()) else { continue }
                let rest = names[(index + 1)...]
                guard let first = rest.first else { break }
                let identifier = rest.count == 1 || kind == .previews ? AppleNotesFiles.identifier(startingIn: first) : first.uppercased()
                files[kind, default: [:]][identifier, default: []].append(Found(file: file, folders: Array(rest.dropFirst().dropLast())))
                if kind == .media { mediaPaths.insert(file.path) }
                break
            }
        }
    }

    /// The identifier a file's name starts with: its first 36 characters where they are one, else the name without its
    /// extension.
    private static func identifier(startingIn name: String) -> String {
        let start = name.prefix(36)
        var lengths = [0]
        for character in start {
            if character == "-" { lengths.append(0) } else { lengths[lengths.count - 1] += 1 }
        }
        if lengths == [8, 4, 4, 4, 12] { return start.uppercased() }
        return String(name[..<(name.lastIndex(of: ".") ?? name.endIndex)]).uppercased()
    }

    /// The file `kind` holds for `identifier`: the one called `name` when that is given, of the newest generation, or of one
    /// of `generations`.
    func file(_ kind: Kind, of identifier: String, named name: String = "", generations: [String]) -> ExportFile? {
        // Two folders below an identifier are a generation and a document that is a folder itself: no file of the note's.
        var found = (files[kind]?[identifier] ?? []).filter { $0.folders.count <= 1 }
        if kind == .previews { return preview(found) }
        let named = found.filter { !name.isEmpty && $0.file.name.lowercased() == name.lowercased() }
        if !named.isEmpty { found = named }
        if let current = found.first(where: { candidate in candidate.folders.contains(where: { generations.contains($0) }) }) { return current.file }
        return found.max(by: { AppleNotesFiles.isOlder($0.folders, than: $1.folders) })?.file
    }

    /// Whether the generation `left` is older than `right`: its name starts with a number, `12_<identifier>`.
    private static func isOlder(_ left: [String], than right: [String]) -> Bool {
        func number(_ names: [String]) -> Int {
            names.first.flatMap { Int($0.prefix(while: { $0.isASCII && $0.isNumber })) } ?? -1
        }
        return number(left) < number(right)
    }

    /// The largest preview, one for a light page before one for a dark page, whose name ends in 1.
    private func preview(_ found: [Found]) -> ExportFile? {
        func isDark(_ file: ExportFile) -> Bool {
            let stem = file.name[..<(file.name.lastIndex(of: ".") ?? file.name.endIndex)]
            return stem.split(separator: "-").last == "1"
        }
        return found.map { $0.file }.max { left, right in
            isDark(left) == isDark(right) ? left.size < right.size : isDark(left)
        }
    }

    /// The extension of the picture or document that starts with `bytes`, as Notes has called pictures of drawings `.jpg`
    /// that are not. `nil` for another file.
    static func pathExtension(ofFileStartingWith bytes: [UInt8]) -> String? {
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if bytes.starts(with: Array("%PDF".utf8)) { return "pdf" }
        if bytes.count >= 12, Array(bytes[4..<8]) == Array("ftyp".utf8), ["heic", "heix", "mif1"].contains(String(decoding: bytes[8..<12], as: UTF8.self)) { return "heic" }
        return nil
    }
}
