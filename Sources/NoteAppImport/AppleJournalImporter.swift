/**
 * File: AppleJournalImporter.swift
 * --------------------------------
 * Layer: Note apps
 * Description: Imports the export of Apple's Journal, a web page an entry with its pictures, films and recordings, into
 *              a vault: a note an entry, with its day, its text and its files.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import ImporterCore

/// Imports the folder Apple's Journal exports: `AppleJournalEntries`, with an `index.html`, a page an entry in `Entries`
/// and the files in `Resources`.
///
/// Apple describes how to export, and nothing of what the pages hold. The classes read here (`pageHeader`, `title`) are
/// those the exports show. A page without them is imported whole, its date taken from its file's name.
public enum AppleJournalImporter {
    private struct PlannedEntry {
        var file: ExportFile
        var title: String
        var day: String?
        /// Whether the page's header is the day, and so needs no place in the text.
        var hidesHeader: Bool
        var path: VaultPath
    }

    /// Imports the entries in `tree` into `destination`.
    public static func importExport(_ tree: ExportFileTree, into destination: any ImportDestination,
                                    options: AppImportOptions) async throws -> AppImportResult {
        let entryFiles = tree.files.filter { $0.name.lowercased().hasSuffix(".html") && $0.pathComponents.dropLast().last == "Entries" }
        guard !entryFiles.isEmpty else {
            throw AppImportError.nothingToImport(format: "Apple's Journal",
                                                 hint: "In the Settings app of the iPhone, choose Apps, Journal, Export All Journal Entries, and choose the folder or .zip it gives.")
        }
        var session = try await ImportSession(format: "Apple Journal", tree: tree, destination: destination, options: options)
        var entries: [PlannedEntry] = []
        for file in entryFiles where !session.isCancelled() {
            do {
                let (document, _) = try await read(file)
                let header = text(ofClass: "pageHeader", in: document)
                let headerDay = day(in: header)
                let day = CivilDateTime.reading(iso8601: String(file.name.prefix(10)))?.dateTime.dateText ?? headerDay
                let title = text(ofClass: "title", in: document)
                let name = title.isEmpty ? day ?? PlainFilesImporter.stem(of: file) : title
                let path = try await session.claimNote(titled: name, in: session.root)
                entries.append(PlannedEntry(file: file, title: title, day: day, hidesHeader: headerDay != nil, path: path))
            } catch let error as ImportDestinationError {
                throw error
            } catch {
                session.record(.failed, at: nil, "\(file.origin) could not be read: \(ImportReport.text(describing: error)).")
            }
        }
        var files: [String: String] = [:]
        var copies: [(file: ExportFile, path: VaultPath)] = []
        var details = 0
        for file in tree.files where file.pathComponents.dropLast().contains("Resources") {
            if file.name.lowercased().hasSuffix(".json") {
                details += 1
                continue
            }
            let path = try await session.claimAttachment(named: file.name)
            copies.append((file, path))
        }
        for (file, path) in copies { files[ExportPaths.key(file.pathComponents)] = session.linkTarget(of: path) }
        if details > 0 {
            session.record(.leftOut, at: nil, "not imported: \(counted(details, "file")) with details of the entries' suggestions (places, workouts, songs, states of mind), which Apple does not describe. An entry's page shows what it says of them.")
        }
        for (index, entry) in entries.enumerated() {
            if session.isCancelled() { break }
            do {
                try await write(entry, files: files, session: &session)
            } catch {
                session.record(.failed, at: entry.path, "the entry could not be imported: \(ImportReport.text(describing: error)).")
            }
            session.options.progress?(index + 1, entries.count)
        }
        for (file, path) in copies where !session.isCancelled() { await session.copy(file, to: path) }
        return try await session.finish()
    }

    private static func read(_ file: ExportFile) async throws -> (document: HTMLDocument, finding: String?) {
        let text = ExportText(try await file.contents(maximumSize: 64 * 1_048_576))
        return (HTMLDocument(text.text, maximumDepth: HTMLContentReader<JournalResolver>.maximumDepth, closesImpliedElements: true), text.finding)
    }

    private static func text(ofClass name: String, in document: HTMLDocument) -> String {
        let text = document.firstElement(where: { $0.hasClass(name) })?.textContent ?? ""
        return text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// The day a header names in English, `Friday, January 5, 2024`.
    static func day(in header: String) -> String? {
        let words = header.split(separator: " ").map(String.init)
        guard words.count >= 3 else { return nil }
        for start in 0...(words.count - 3) {
            if let day = DailyNoteTitle.date(ofTitle: words[start..<(start + 3)].joined(separator: " ")) { return day }
        }
        return nil
    }

    private static func write(_ entry: PlannedEntry, files: [String: String], session: inout ImportSession) async throws {
        let (document, finding) = try await read(entry.file)
        var frontMatter = FrontMatter()
        ImportSession.keepTitle(entry.title, of: entry.path, in: &frontMatter)
        if let day = entry.day { frontMatter.set("created", to: .date(day)) }
        let resolver = JournalResolver(files: files, folder: Array(entry.file.pathComponents.dropLast()))
        var reader = HTMLContentReader(resolver: resolver, hiddenClasses: ["title"] + (entry.hidesHeader ? ["pageHeader"] : []))
        let blocks = reader.blocks(of: document.firstElement(where: { $0.tagName == "body" }) ?? document.root)
        try await session.writeNote(frontMatter, body: MarkdownWriter.markdown(for: blocks), at: entry.path)
        if let finding { session.record(.simplified, at: entry.path, finding) }
        session.record(reader.findings, at: entry.path)
    }
}

/// Where the files of a journal entry are.
private struct JournalResolver: HTMLReferenceResolving {
    let files: [String: String]
    let folder: [String]

    func link(to address: String, label: String) -> ResolvedReference {
        media(at: address)
    }

    func media(at address: String) -> ResolvedReference {
        if let path = ExportPaths.resolved(address, from: folder) {
            if let target = files[ExportPaths.key(path)] { return .vault(target: target, name: nil) }
        }
        if case .address(let outside) = WebReference.outside(address) { return .address(outside) }
        return address.contains(":") ? .none : .missing(String(address.split(separator: "/").last ?? Substring(address)))
    }
}
