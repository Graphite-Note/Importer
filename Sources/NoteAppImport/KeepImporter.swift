/**
 * File: KeepImporter.swift
 * ------------------------
 * Layer: Note apps
 * Description: Imports Google Keep's notes from a Google Takeout export into a vault: text and lists with their check
 *              marks, labels as tags, colors, pinned and archived notes, pictures and recordings, link previews, and the
 *              times.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import ImporterCore

/// Imports the notes of Google Keep from Google Takeout: a folder `Keep` with a JSON file a note, a web page of the same
/// note beside it, and the pictures and recordings.
///
/// Google documents no schema of these files. The names read here are those the exports show, and any that is missing
/// leaves its part out.
public enum KeepImporter {
    private struct PlannedNote {
        var file: ExportFile
        var title: String
        /// Whether the title is the note's own, not made from its text or date.
        var hasOwnTitle: Bool
        var path: VaultPath
        var attachments: [(name: String, path: VaultPath?)]
    }

    /// Imports the notes in `tree` into `destination`.
    public static func importExport(_ tree: ExportFileTree, into destination: any ImportDestination,
                                    options: AppImportOptions) async throws -> AppImportResult {
        let noteFiles = tree.files.filter { $0.name.lowercased().hasSuffix(".json") && isInKeepFolder($0, of: tree) }
        guard !noteFiles.isEmpty else {
            throw AppImportError.nothingToImport(format: "Google Keep", hint: "In Google Takeout, export Keep alone and choose the .zip it gives.")
        }
        var session = try await ImportSession(format: "Google Keep", tree: tree, destination: destination, options: options)
        // The pictures by their name, and by their name without its extension, which some notes give another.
        var mediaFiles: [String: ExportFile] = [:]
        var mediaStems: [String: String] = [:]
        for file in tree.files where isInKeepFolder(file, of: tree) {
            let name = file.name.lowercased()
            if name.hasSuffix(".json") || name.hasSuffix(".html") || name == "labels.txt" { continue }
            mediaFiles[name] = file
            mediaStems[stem(name)] = name
        }

        var notes: [PlannedNote] = []
        var places: [String: VaultPath] = [:]
        for file in noteFiles where !session.isCancelled() {
            do {
                let value = try await read(file)
                guard value["textContent"] != nil || value["listContent"] != nil || value["userEditedTimestampUsec"] != nil || value["title"] != nil else {
                    session.record(.leftOut, at: nil, "\(file.origin) holds no note of Google Keep.")
                    continue
                }
                let own = value["title"]?.string?.trimmingSpacesAndLineBreaks() ?? ""
                let title = own.isEmpty ? derivedTitle(of: value) : own
                if value["isTrashed"]?.bool == true, !session.options.importsTrashedNotes {
                    session.record(.leftOut, at: nil, "the note “\(title)” is in Google Keep's trash and was not imported.")
                    continue
                }
                var folder = session.root
                if value["isTrashed"]?.bool == true {
                    folder = session.folder(named: "Trash", in: folder)
                } else if value["isArchived"]?.bool == true {
                    folder = session.folder(named: "Archive", in: folder)
                }
                var note = PlannedNote(file: file, title: title, hasOwnTitle: !own.isEmpty, path: try await session.claimNote(titled: title, in: folder),
                                       attachments: [])
                for attachment in value["attachments"]?.elements ?? [] {
                    guard let name = attachment["filePath"]?.string?.lowercased(), !name.isEmpty else { continue }
                    guard let found = mediaFiles[name] != nil ? name : mediaStems[stem(name)], let media = mediaFiles[found] else {
                        note.attachments.append((name, nil))
                        continue
                    }
                    if places[found] == nil { places[found] = try await session.claimAttachment(named: media.name) }
                    note.attachments.append((name, places[found]))
                }
                notes.append(note)
            } catch let error as ImportDestinationError {
                throw error
            } catch {
                session.record(.failed, at: nil, "\(file.origin) could not be read: \(ImportReport.text(describing: error)).")
            }
        }

        for (index, note) in notes.enumerated() {
            if session.isCancelled() { break }
            do {
                try await write(note, value: try await read(note.file), session: &session)
            } catch {
                session.record(.failed, at: note.path, "the note could not be imported: \(ImportReport.text(describing: error)).")
            }
            session.options.progress?(index + 1, notes.count)
        }
        for (name, path) in places.sorted(by: { $0.key < $1.key }) where !session.isCancelled() {
            if let file = mediaFiles[name] { await session.copy(file, to: path) }
        }
        let unused = mediaFiles.keys.filter { places[$0] == nil }.count
        if unused > 0 { session.record(.leftOut, at: nil, "not copied: \(counted(unused, "picture or file")) that no imported note shows.") }
        return try await session.finish()
    }

    /// Whether a file is Keep's: in the folder named `Keep`, or anywhere when the export has no such folder.
    private static func isInKeepFolder(_ file: ExportFile, of tree: ExportFileTree) -> Bool {
        let folders = file.pathComponents.dropLast()
        return folders.contains("Keep") || folders.count <= 1 && !folders.contains("Takeout")
    }

    private static func stem(_ name: String) -> String {
        name.lastIndex(of: ".").map { String(name[..<$0]) } ?? name
    }

    private static func read(_ file: ExportFile) async throws -> JSONValue {
        try JSONValue.parse(Array(ExportText(try await file.contents(maximumSize: 64 * 1_048_576)).text.utf8), maximumDepth: 64)
    }

    /// The name of a note without a title: its first words, else the day it was made.
    private static func derivedTitle(of value: JSONValue) -> String {
        if let title = PlainText.title(from: value["textContent"]?.string ?? "") { return title }
        for item in value["listContent"]?.elements ?? [] {
            if let title = PlainText.title(from: item["text"]?.string ?? "") { return title }
        }
        let microseconds = microseconds(value["createdTimestampUsec"]) ?? microseconds(value["userEditedTimestampUsec"])
        guard let day = microseconds.flatMap({ CivilDateTime(secondsSince1970: $0 / 1_000_000) }) else { return "Keep note" }
        return "Keep note " + day.dateText
    }

    /// Microseconds since 1970, written as a number or as text.
    private static func microseconds(_ value: JSONValue?) -> Int64? {
        (value?.numberText ?? value?.string).flatMap { Int64($0) }.flatMap { $0 > 0 ? $0 : nil }
    }

    private static func write(_ note: PlannedNote, value: JSONValue, session: inout ImportSession) async throws {
        var findings = ReaderFindings()
        var frontMatter = FrontMatter()
        if note.hasOwnTitle { ImportSession.keepTitle(note.title, of: note.path, in: &frontMatter) }
        let labels = (value["labels"]?.elements ?? []).compactMap { $0["name"]?.string }
        let tags = session.tags(labels)
        if !tags.isEmpty { frontMatter.set("tags", to: .list(tags)) }
        if let created = microseconds(value["createdTimestampUsec"]).flatMap({ session.dateTime(secondsSince1970: $0 / 1_000_000) }) {
            frontMatter.set("created", to: created)
        }
        if let updated = microseconds(value["userEditedTimestampUsec"]).flatMap({ session.dateTime(secondsSince1970: $0 / 1_000_000) }) {
            frontMatter.set("updated", to: updated)
        }
        if let color = value["color"]?.string, color != "DEFAULT", !color.isEmpty { frontMatter.set("color", to: .text(color.lowercased())) }
        if value["isPinned"]?.bool == true { frontMatter.set("pinned", to: .checkbox(true)) }
        if value["isArchived"]?.bool == true { frontMatter.set("archived", to: .checkbox(true)) }

        var blocks: [MarkdownBlock] = []
        for attachment in note.attachments {
            if let path = attachment.path {
                blocks.append(.paragraph([session.wikiLink(to: path, isEmbed: true)]))
            } else {
                findings.add(.leftOut, "a picture or file the export does not hold was marked in its place (\(attachment.name))")
                blocks.append(.paragraph([.emphasis([.text("(not in the export: \(attachment.name))")])]))
            }
        }
        let text = value["textContent"]?.string ?? ""
        let knownTags = Set(labels.filter { TagName.cleaned($0) == $0 })
        blocks += styledBlocks(html: value["textContentHtml"]?.string, findings: &findings)
            ?? (text.isEmpty ? [] : [.paragraph(PlainText.inlines(ExportText.withLineFeeds(text), tags: knownTags))])
        let items = (value["listContent"]?.elements ?? []).map { item -> MarkdownListItem in
            let styled = styledBlocks(html: item["textHtml"]?.string, findings: &findings)
            return MarkdownListItem(checkbox: item["isChecked"]?.bool ?? false,
                                    blocks: styled ?? [.paragraph(PlainText.inlines(item["text"]?.string ?? "", tags: knownTags))])
        }
        if !items.isEmpty { blocks.append(.bulletList(items)) }

        // The previews Keep shows under a note, for the links its text does not hold itself.
        var links: [MarkdownListItem] = []
        for annotation in value["annotations"]?.elements ?? [] {
            guard let address = annotation["url"]?.string, case .address = WebReference.outside(address), !text.contains(text: address) else { continue }
            let title = annotation["title"]?.string?.trimmingSpacesAndLineBreaks() ?? ""
            let description = annotation["description"]?.string?.trimmingSpacesAndLineBreaks() ?? ""
            links.append(MarkdownListItem(blocks: [.paragraph([.link(destination: address, label: [.text(title.isEmpty ? address : title)])]
                + (description.isEmpty ? [] : [.text(": " + description.split(whereSeparator: { $0.isNewline }).joined(separator: " "))]))]))
        }
        if !links.isEmpty { blocks.append(.bulletList(links)) }
        if !(value["sharees"]?.elements ?? []).isEmpty { findings.add(.leftOut, "the people the note is shared with were left out") }
        for (key, _) in value.members where !knownKeys.contains(key) {
            session.recordOnce(.simplified, "Google Keep's value “\(key)” was left out")
        }
        try await session.writeNote(frontMatter, body: MarkdownWriter.markdown(for: blocks), at: note.path)
        session.record(findings, at: note.path)
    }

    private static let knownKeys: Set<String> = [
        "title", "textContent", "textContentHtml", "listContent", "labels", "annotations", "attachments", "isPinned", "isArchived", "isTrashed",
        "color", "createdTimestampUsec", "userEditedTimestampUsec", "sharees",
    ]

    /// The blocks of a text's web form when it holds a style that the plain text lacks, `nil` otherwise.
    private static func styledBlocks(html: String?, findings: inout ReaderFindings) -> [MarkdownBlock]? {
        guard let html, ["font-weight:700", "font-weight:bold", "font-style:italic", "underline", "line-through", "<h1", "<h2", "<h3", "<b>", "<i>",
                         "<u>", "<s>", "<strong", "<em", "<ul", "<ol"].contains(where: { html.contains(text: $0) })
        else { return nil }
        var reader = HTMLContentReader(resolver: NoReferences())
        let blocks = reader.blocks(of: HTMLDocument(html, maximumDepth: HTMLContentReader<NoReferences>.maximumDepth).root)
        findings.add(reader.findings)
        return blocks.isEmpty ? nil : blocks
    }
}
