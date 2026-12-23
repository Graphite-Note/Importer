/**
 * File: AppImporter.swift
 * -----------------------
 * Layer: Note apps
 * Description: Tells which app's export a set of files is, from their names and first bytes, and imports it with that
 *              app's importer.
 *
 * Authors: Bahey Shalash
 * Version: 0.3
 * Date: 23/12/2026
 */

import ImporterCore
import NotionImport

/// The exports the package tells apart.
public enum ExportFormat: String, CaseIterable, Sendable {
    /// Notion's HTML export, read by `NotionHTMLImporter`.
    case notion
    /// Notion's other export, Markdown and CSV, which holds less than the HTML one.
    case notionMarkdown = "notion-markdown"
    case evernote
    /// TextBundles and TextPacks, Bear's backups among them.
    case textBundle = "textbundle"
    case googleKeep = "keep"
    case roam
    case logseq
    case appleJournal = "apple-journal"
    /// The library of Notes on the Mac, its folder rather than an export.
    case appleNotes = "apple-notes"
    /// Sections of Microsoft OneNote, `.one`.
    case oneNote = "onenote"
    case tomboy
    /// Samsung Notes' own files, which are recognised to say why they are not read.
    case samsungNotes = "samsung-notes"
    case markdown
    case html
    case csv

    /// The name a person knows the format by.
    public var displayName: String {
        switch self {
        case .notion: return "Notion"
        case .notionMarkdown: return "Notion (Markdown and CSV)"
        case .evernote: return "Evernote"
        case .textBundle: return "Bear and TextBundle"
        case .googleKeep: return "Google Keep"
        case .roam: return "Roam Research"
        case .logseq: return "Logseq"
        case .appleJournal: return "Apple Journal"
        case .appleNotes: return "Apple Notes"
        case .oneNote: return "OneNote"
        case .tomboy: return "Tomboy"
        case .samsungNotes: return "Samsung Notes"
        case .markdown: return "Markdown"
        case .html: return "HTML"
        case .csv: return "CSV"
        }
    }
}

/// One import for every note app's export: `recognise` tells whose it is, `importExport` imports it.
public enum AppImporter {
    /// How many files' first bytes are read to tell formats of the same extension apart.
    private static let sampledFileCount = 12

    /// The format of the export `tree`, `nil` when it is none of those known. The names of its files tell most formats
    /// apart, their first bytes the ones that share an extension.
    public static func recognise(_ tree: ExportFileTree) async -> ExportFormat? {
        let files = tree.files.filter { !ExportFileTree.isMacOSMetadata($0.pathComponents) }
        var extensions: [String: Int] = [:]
        for file in files { extensions[PlainFilesImporter.pathExtension(of: file), default: 0] += 1 }
        func has(_ name: String) -> Bool { extensions[name] != nil }
        func hasFolder(_ names: [String]) -> Bool { files.contains { $0.pathComponents.dropLast().contains(where: { names.contains($0) }) } }

        // First, as the library holds the files of its notes, which may be of any kind.
        if files.contains(where: { $0.name.lowercased() == AppleNotesImporter.databaseName.lowercased() }) { return .appleNotes }
        // Likewise, a notebook may have files of any kind beside its sections.
        if await holdsOneNote(files) { return .oneNote }
        if has("enex") { return .evernote }
        if has("textpack") || has("bear2bk") || has("bearbk") || files.contains(where: { $0.pathComponents.dropLast().contains(where: { $0.lowercased().hasSuffix(".textbundle") }) }) {
            return .textBundle
        }
        if hasFolder(["AppleJournalEntries"]) || files.contains(where: { $0.pathComponents.dropLast().last == "Entries" && $0.name.hasSuffix(".html") }) && hasFolder(["Resources"]) {
            return .appleJournal
        }
        if let notion = await notionFormat(of: files) { return notion }
        if files.contains(where: { $0.name == "config.edn" && $0.pathComponents.dropLast().last == "logseq" })
            || hasFolder(["journals"]) && hasFolder(["pages"]) && (has("md") || has("markdown") || has("org")) { return .logseq }
        for file in files.filter({ PlainFilesImporter.pathExtension(of: $0) == "json" }).prefix(sampledFileCount) {
            if let format = await formatOfJSON(file) { return format }
        }
        for file in files.filter({ PlainFilesImporter.pathExtension(of: $0) == "note" }).prefix(sampledFileCount) {
            let start = ExportText(await firstBytes(of: file)).text
            if start.contains(text: "<note") { return .tomboy }
        }
        if has("md") || has("markdown") { return .markdown }
        if has("html") || has("htm") { return .html }
        if has("csv") || has("tsv") { return .csv }
        if has("sdocx") || has("sdoc") { return .samsungNotes }
        return nil
    }

    /// Whether one of `files` starts as a file of OneNote does. Files with other names are looked at when there are few, as
    /// for a section picked alone.
    private static func holdsOneNote(_ files: [ExportFile]) async -> Bool {
        let named = files.filter { OneNoteImporter.isNamedAsOneNote($0) }
        for file in named.isEmpty && files.count <= sampledFileCount ? files : Array(named.prefix(sampledFileCount)) where await OneNoteImporter.kind(of: file) != nil { return true }
        return false
    }

    /// The first piece of a file, empty when it cannot be read.
    private static func firstBytes(of file: ExportFile) async -> [UInt8] {
        do {
            var reader = try await file.openReader()
            return Array((try await reader.read() ?? []).prefix(65_536))
        } catch {
            return []
        }
    }

    /// Notion's exports: most names end with a page's identifier, and the pages have Notion's own layout.
    private static func notionFormat(of files: [ExportFile]) async -> ExportFormat? {
        let named = files.filter { file in
            guard let name = NotionExportEntryName(file.name), !name.title.isEmpty else { return false }
            return ["html", "md", "csv"].contains(name.pathExtension ?? "")
        }
        if named.contains(where: { $0.name.lowercased().hasSuffix(".html") }) { return .notion }
        if !named.isEmpty { return .notionMarkdown }
        for file in files.filter({ PlainFilesImporter.pathExtension(of: $0) == "html" }).prefix(sampledFileCount) {
            let start = ExportText(await firstBytes(of: file)).text
            if start.contains(text: "class=\"page-body\""), start.contains(text: "class=\"page ") { return .notion }
        }
        return nil
    }

    /// Google Keep's notes and Roam's graphs are both `.json`.
    private static func formatOfJSON(_ file: ExportFile) async -> ExportFormat? {
        let start = ExportText(await firstBytes(of: file)).text
        let first = start.first(where: { !$0.isWhitespace })
        if first == "{", ["\"userEditedTimestampUsec\"", "\"isTrashed\"", "\"textContent\"", "\"listContent\""].filter({ start.contains(text: $0) }).count >= 2 {
            return .googleKeep
        }
        if first == "[", start.contains(text: "\"title\""), ["\"children\"", "\"uid\"", "\"edit-time\""].contains(where: { start.contains(text: $0) }) { return .roam }
        return nil
    }

    /// Imports `tree` into `destination` with the importer of its format, or of `format` when the host names one.
    ///
    /// `temporaryStorage` holds notes packed in zips of their own, and a database or a section of OneNote inside a zip, while they are read.
    /// `exportYear` is the year Notion's dates without one are read in.
    public static func importExport(_ tree: ExportFileTree, as format: ExportFormat? = nil, into destination: any ImportDestination,
                                    options: AppImportOptions, temporaryStorage: any TemporaryStorage, exportYear: Int) async throws -> AppImportResult {
        var chosen = format
        if chosen == nil { chosen = await recognise(tree) }
        guard let chosen else { throw AppImportError.notRecognised }
        switch chosen {
        case .notion:
            let notionOptions = NotionHTMLImportOptions(destinationFolder: options.destinationFolder, exportName: options.exportName,
                                                        importDate: options.importDate, exportYear: exportYear, progress: options.progress)
            let result = try await NotionHTMLImporter.importExport(tree, into: destination, options: notionOptions)
            return AppImportResult(report: result.report, reportPath: result.reportPath, propertyTypes: result.propertyTypes, wasCancelled: result.wasCancelled)
        case .notionMarkdown:
            throw AppImportError.unsupported("This is Notion's Markdown and CSV export, which leaves out much of what Notion holds. Export again from Notion "
                + "with the format HTML, and choose that file.")
        case .evernote: return try await EvernoteImporter.importExport(tree, into: destination, options: options)
        case .textBundle:
            return try await TextBundleImporter.importExport(await tree.openingPackedNotes(temporaryStorage: temporaryStorage), into: destination, options: options)
        case .googleKeep: return try await KeepImporter.importExport(tree, into: destination, options: options)
        case .roam: return try await RoamImporter.importExport(tree, into: destination, options: options)
        case .logseq: return try await LogseqImporter.importExport(tree, into: destination, options: options)
        case .appleJournal: return try await AppleJournalImporter.importExport(tree, into: destination, options: options)
        case .appleNotes: return try await AppleNotesImporter.importExport(tree, into: destination, options: options, temporaryStorage: temporaryStorage)
        case .oneNote: return try await OneNoteImporter.importExport(tree, into: destination, options: options, temporaryStorage: temporaryStorage)
        case .tomboy: return try await TomboyImporter.importExport(tree, into: destination, options: options)
        case .samsungNotes:
            throw AppImportError.unsupported("Samsung Notes' own files (.sdocx) are not read: Samsung does not publish what they hold. In Samsung Notes, choose "
                + "Save as file, Text file or Microsoft Word file, and use that file.")
        case .markdown: return try await PlainFilesImporter.importExport(tree, kind: .markdown, into: destination, options: options)
        case .html: return try await PlainFilesImporter.importExport(tree, kind: .html, into: destination, options: options)
        case .csv: return try await PlainFilesImporter.importExport(tree, kind: .csv, into: destination, options: options)
        }
    }
}
