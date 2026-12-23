/**
 * File: TextBundleImporter.swift
 * ------------------------------
 * Layer: Note apps
 * Description: Imports TextBundles, TextPacks and Bear's backups (.bear2bk, a zip of TextBundles) into a vault: each
 *              bundle a note, its pictures and files beside it, its dates and flags as properties, and links between the
 *              notes kept.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import ImporterCore

/// Imports TextBundles (textbundle.org's format 1 and 2): folders holding a note's text, its files in `assets` and an
/// `info.json`.
///
/// Bear's backups are zips of TextBundles whose `info.json` holds Bear's own values under `net.shinyfrog.bear`:
/// `creationDate`, `modificationDate`, `pinned`, `archived`, `trashed`, `encrypted` and an identifier. Bear does not
/// document them, so each is read in the forms seen (a flag as a number or a boolean, a date as ISO 8601 text or as
/// seconds), and a missing one leaves its property out.
public enum TextBundleImporter {
    /// One bundle's files.
    private struct Bundle {
        var name: String
        var text: ExportFile?
        var info: ExportFile?
        var assets: [(key: String, file: ExportFile)] = []
    }

    /// A bundle read and placed.
    private struct PlannedNote {
        var bundle: Bundle
        var title: String
        var path: VaultPath
        var frontMatter: FrontMatter
        var isBear: Bool
        var findings: ReaderFindings
        var assets: [(key: String, file: ExportFile, path: VaultPath)] = []
    }

    static let bearKey = "net.shinyfrog.bear"

    /// Imports the bundles in `tree` into `destination`.
    public static func importExport(_ tree: ExportFileTree, into destination: any ImportDestination,
                                    options: AppImportOptions) async throws -> AppImportResult {
        let bundles = collect(tree)
        guard !bundles.isEmpty else {
            throw AppImportError.nothingToImport(format: "Bear or another app writing TextBundles",
                                                 hint: "In Bear, choose File, Backup Notes, and choose the .bear2bk file it writes.")
        }
        let isBackup = options.exportName.lowercased().contains(text: ".bear")
        var session = try await ImportSession(format: isBackup ? "Bear" : "TextBundle", tree: tree, destination: destination, options: options)
        var notes: [PlannedNote] = []
        var identifiers: [String: Int] = [:]
        for bundle in bundles where !session.isCancelled() {
            guard let (note, identifier) = try await plan(bundle, session: &session) else { continue }
            if let identifier { identifiers[identifier.lowercased()] = notes.count }
            notes.append(note)
        }

        var dialect = BearMarkdown()
        for note in notes where dialect.notesByTitle[note.title.lowercased()] == nil {
            dialect.notesByTitle[note.title.lowercased()] = session.linkTarget(of: note.path)
        }
        for (identifier, index) in identifiers { dialect.notesByIdentifier[identifier] = session.linkTarget(of: notes[index].path) }
        for (index, note) in notes.enumerated() {
            if session.isCancelled() { break }
            await write(note, dialect: dialect, session: &session)
            session.options.progress?(index + 1, notes.count)
        }
        return try await session.finish()
    }

    /// The bundles of an export: the files under each folder whose name ends with `.textbundle`.
    private static func collect(_ tree: ExportFileTree) -> [Bundle] {
        var bundles: [Bundle] = []
        var indices: [String: Int] = [:]
        for file in tree.files {
            guard let folder = file.pathComponents.dropLast().lastIndex(where: { $0.lowercased().hasSuffix(".textbundle") }) else { continue }
            let key = file.pathComponents[...folder].joined(separator: "/")
            let index = indices[key] ?? bundles.count
            if index == bundles.count {
                indices[key] = index
                bundles.append(Bundle(name: String(file.pathComponents[folder].dropLast(".textbundle".count))))
            }
            let inside = file.pathComponents[(folder + 1)...]
            let name = file.name.lowercased()
            if inside.count == 1, name.hasPrefix("text.") {
                bundles[index].text = file
            } else if inside.count == 1, name == "info.json" {
                bundles[index].info = file
            } else {
                bundles[index].assets.append((inside.joined(separator: "/").lowercased(), file))
            }
        }
        return bundles
    }

    private static func plan(_ bundle: Bundle, session: inout ImportSession) async throws -> (PlannedNote, identifier: String?)? {
        guard let textFile = bundle.text else {
            session.record(.leftOut, at: nil, "the bundle “\(bundle.name)” holds no text and was not imported.")
            return nil
        }
        var findings = ReaderFindings()
        var info = JSONValue.object([])
        if let file = bundle.info {
            do {
                info = try JSONValue.parse(try await file.contents(maximumSize: 16 * 1_048_576), maximumDepth: 64)
            } catch {
                findings.add(.simplified, "the note's info.json could not be read (\(ImportReport.text(describing: error))): its dates and flags were left out")
            }
        }
        let bear = info[bearKey]
        if isSet(bear?["encrypted"]) {
            session.record(.leftOut, at: nil, "the note “\(bundle.name)” is encrypted in Bear and was not imported: remove its encryption in Bear and export again.")
            return nil
        }
        let isTrashed = isSet(bear?["trashed"])
        if isTrashed, !session.options.importsTrashedNotes {
            session.record(.leftOut, at: nil, "the note “\(bundle.name)” is in Bear's trash and was not imported.")
            return nil
        }
        let text: String
        do {
            text = ExportText(try await textFile.contents(maximumSize: 64 * 1_048_576)).text
        } catch {
            session.record(.failed, at: nil, "\(textFile.origin) could not be read: \(ImportReport.text(describing: error)).")
            return nil
        }
        let title = (bear == nil ? nil : headingTitle(of: text)) ?? (bundle.name.isEmpty ? VaultFileName.untitledStem : bundle.name)
        var folder = session.root
        if isTrashed {
            folder = session.folder(named: "Trash", in: folder)
        } else if isSet(bear?["archived"]) {
            folder = session.folder(named: "Archive", in: folder)
        }
        var frontMatter = FrontMatter()
        let path = try await session.claimNote(titled: title, in: folder)
        ImportSession.keepTitle(title, of: path, in: &frontMatter)
        if let created = date(bear?["creationDate"], session: &session) { frontMatter.set("created", to: created) }
        if let updated = date(bear?["modificationDate"], session: &session) { frontMatter.set("updated", to: updated) }
        if isSet(bear?["pinned"]) { frontMatter.set("pinned", to: .checkbox(true)) }
        if isSet(bear?["archived"]) { frontMatter.set("archived", to: .checkbox(true)) }
        if let source = info["sourceURL"]?.string, !source.isEmpty, !source.hasPrefix("file:") { frontMatter.set("source", to: .text(source)) }
        var note = PlannedNote(bundle: bundle, title: title, path: path, frontMatter: frontMatter, isBear: bear != nil, findings: findings)
        for (key, file) in bundle.assets {
            note.assets.append((key, file, try await session.claimAttachment(named: file.name)))
        }
        let identifier = bear?["uniqueIdentifier"]?.string ?? bear?["bear-note-unique-identifier"]?.string
        return (note, identifier)
    }

    private static func write(_ note: PlannedNote, dialect: BearMarkdown, session: inout ImportSession) async {
        var findings = note.findings
        do {
            guard let file = note.bundle.text else { return }
            let decoded = ExportText(try await file.contents(maximumSize: 64 * 1_048_576))
            if let finding = decoded.finding { findings.add(.simplified, finding) }
            var dialect = dialect
            for asset in note.assets { dialect.files[asset.key] = session.linkTarget(of: asset.path) }
            let (lines, text) = NoteHeader.split(decoded.text)
            var body = MarkdownRewriter.rewrite(text, with: &dialect)
            findings.add(dialect.findings)
            let unshown = note.assets.filter { !dialect.shownFiles.contains($0.key) }
            if !unshown.isEmpty {
                if !body.hasSuffix("\n") { body += "\n" }
                body += "\n" + unshown.map { MarkdownRewriter.wikiLink(session.linkTarget(of: $0.path), isEmbed: true) }.joined(separator: "\n") + "\n"
                findings.add(.simplified, "files the bundle holds without showing them in its text were added at its end")
            }
            try await session.writeNote(note.frontMatter, keeping: lines, body: body, at: note.path)
        } catch {
            findings.add(.failed, "the note could not be imported: \(ImportReport.text(describing: error))")
        }
        session.record(findings, at: note.path)
        for asset in note.assets { await session.copy(asset.file, to: asset.path) }
    }

    /// The text of the heading a note starts with: its title in Bear.
    private static func headingTitle(of text: String) -> String? {
        guard let line = NoteHeader.split(text).body.split(separator: "\n").first(where: { !$0.trimmingSpaces().isEmpty }), line.hasPrefix("# ") else { return nil }
        let title = line.dropFirst(2).trimmingSpaces()
        return title.isEmpty ? nil : title
    }

    /// Whether a flag is set: `1` or `true`.
    static func isSet(_ value: JSONValue?) -> Bool {
        value?.bool == true || (value?.integer ?? 0) != 0
    }

    /// A date written as ISO 8601 text or as seconds: since 1970, or since 2001 (Apple's reference date) for a number too
    /// small to be a day since Bear exists.
    private static func date(_ value: JSONValue?, session: inout ImportSession) -> PropertyValue? {
        if let text = value?.string { return session.dateTime(iso8601: text) }
        guard let text = value?.numberText, let whole = text.split(separator: ".").first, let seconds = Int64(whole) else { return nil }
        return session.dateTime(secondsSince1970: seconds < 1_300_000_000 ? seconds + 978_307_200 : seconds)
    }
}
