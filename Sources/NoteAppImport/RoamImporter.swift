/**
 * File: RoamImporter.swift
 * ------------------------
 * Layer: Note apps
 * Description: Imports Roam Research's JSON export into a vault: a note a page and a day, its blocks as nested lists,
 *              block references as links to block identifiers, tasks as check boxes, and the attributes at a page's
 *              start as properties.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import ImporterCore

/// Imports the pages of a Roam Research graph from its JSON export.
///
/// Roam publishes no description of the file: an array of pages, each with a `title` and the blocks in `children`, each
/// block with its `string`, `uid`, `create-time` and `edit-time` in milliseconds, a `heading` level and `children` of its
/// own. How a numbered view is written (`view-type`) is uncertain and read leniently.
///
/// The file is read three times, a page at a time: for the titles and the blocks referred to, for the places of those
/// blocks, and to write the notes.
public enum RoamImporter {
    private struct PlannedPage {
        var title: String
        var path: VaultPath
    }

    /// The deepest a page's JSON is read: two levels a nested block.
    static let maximumDepth = 200

    /// Imports the graphs in `tree` into `destination`.
    public static func importExport(_ tree: ExportFileTree, into destination: any ImportDestination,
                                    options: AppImportOptions) async throws -> AppImportResult {
        let files = tree.files.filter { $0.name.lowercased().hasSuffix(".json") }
        guard !files.isEmpty else {
            throw AppImportError.nothingToImport(format: "Roam Research", hint: "In Roam, choose Export All, JSON, and choose the .zip or .json file it gives.")
        }
        var session = try await ImportSession(format: "Roam Research", tree: tree, destination: destination, options: options)
        for file in tree.files where !file.name.lowercased().hasSuffix(".json") {
            session.record(.leftOut, at: nil, "\(file.origin) is no .json file and was not imported.")
        }

        // The pages by their number in the files, those without content left out.
        var pages: [Int: PlannedPage] = [:]
        var referred: Set<String> = []
        var emptyPages = 0
        var number = 0
        for file in files where !session.isCancelled() {
            do {
                var reader = JSONElementReader(try await file.openReader())
                var pagesOfFile = 0
                while let bytes = try await reader.next() {
                    defer { number += 1 }
                    let page: JSONValue
                    do {
                        page = try JSONValue.parse(bytes, maximumDepth: maximumDepth)
                    } catch {
                        session.record(.failed, at: nil, "page \(number + 1) of \(file.origin) could not be read: \(ImportReport.text(describing: error)).")
                        continue
                    }
                    guard let title = page["title"]?.string, !title.trimmingSpaces().isEmpty else { continue }
                    pagesOfFile += 1
                    guard hasContent(page) else {
                        emptyPages += 1
                        continue
                    }
                    pages[number] = PlannedPage(title: title, path: try await claim(title, session: &session))
                    collectReferences(in: page, into: &referred)
                    if session.isCancelled() { break }
                }
                if pagesOfFile == 0 { session.record(.failed, at: nil, "\(file.origin) holds no page of Roam Research.") }
                if reader.isCutShort { session.record(.failed, at: nil, "\(file.origin) ends inside a page: the pages it still holds whole were imported.") }
            } catch let error as ImportDestinationError {
                throw error
            } catch {
                session.record(.failed, at: nil, "\(file.origin) could not be read whole: \(ImportReport.text(describing: error)).")
            }
        }
        if emptyPages > 0 {
            session.record(.simplified, at: nil, "\(counted(emptyPages, "page")) without content (most are tags and links to a page never written) got no note: links there stay and create one when opened")
        }

        var references = OutlineReferences()
        for index in pages.keys.sorted() {
            if let page = pages[index] { references.addPage(titled: page.title, target: session.linkTarget(of: page.path)) }
        }
        try await forEachPage(of: files, planned: pages, session: &session) { page, planned, _, session in
            let target = session.linkTarget(of: planned.path)
            if let identifier = page["uid"]?.string, referred.contains(identifier) {
                references.blocks[identifier] = OutlineReferences.Block(target: target, text: planned.title)
            }
            addBlocks(of: page, target: target, referred: referred, into: &references)
        }
        let total = pages.count
        var done = 0
        try await forEachPage(of: files, planned: pages, session: &session) { page, planned, path, session in
            do {
                try await write(page, planned: planned, references: references, session: &session)
            } catch {
                session.record(.failed, at: path, "the note could not be written: \(ImportReport.text(describing: error)).")
            }
            done += 1
            session.options.progress?(done, total)
        }
        return try await session.finish()
    }

    /// Reads the planned pages again, in order. What cannot be read was reported by the first reading.
    private static func forEachPage(of files: [ExportFile], planned: [Int: PlannedPage], session: inout ImportSession,
                                    _ body: (JSONValue, PlannedPage, VaultPath, inout ImportSession) async throws -> Void) async throws {
        var number = 0
        for file in files {
            do {
                var reader = JSONElementReader(try await file.openReader())
                while !session.isCancelled(), let bytes = try await reader.next() {
                    defer { number += 1 }
                    guard let page = planned[number] else { continue }
                    try await body(try JSONValue.parse(bytes, maximumDepth: maximumDepth), page, page.path, &session)
                }
            } catch is JSONElementReaderError {
                continue
            } catch is ZipArchiveError {
                continue
            }
        }
    }

    private static func claim(_ title: String, session: inout ImportSession) async throws -> VaultPath {
        guard let day = DailyNoteTitle.date(ofTitle: title) else { return try await session.claimNote(titled: title, in: session.root) }
        return try await session.claimNote(titled: day, in: session.folder(named: "Daily notes", in: session.root))
    }

    private static func hasContent(_ block: JSONValue) -> Bool {
        (block["children"]?.elements ?? []).contains { !($0["string"]?.string ?? "").trimmingSpacesAndLineBreaks().isEmpty || hasContent($0) }
    }

    /// The identifiers written between double parentheses in the blocks of `block`.
    private static func collectReferences(in block: JSONValue, into referred: inout Set<String>) {
        if let text = block["string"]?.string, text.contains(text: "((") {
            for piece in text.pieces(separatedBy: "((").dropFirst() {
                let identifier = String(piece.prefix(while: { $0 != ")" }))
                if RoamMarkdown.isIdentifier(identifier) { referred.insert(identifier) }
            }
        }
        for child in block["children"]?.elements ?? [] { collectReferences(in: child, into: &referred) }
    }

    private static func addBlocks(of block: JSONValue, target: String, referred: Set<String>, into references: inout OutlineReferences) {
        for child in block["children"]?.elements ?? [] {
            if let identifier = child["uid"]?.string, referred.contains(identifier) {
                references.blocks[identifier] = OutlineReferences.Block(target: target + "#^" + OutlineReferences.blockIdentifier(identifier),
                                                                        text: OutlineReferences.plainText(child["string"]?.string ?? ""))
            }
            addBlocks(of: child, target: target, referred: referred, into: &references)
        }
    }

    private static func write(_ page: JSONValue, planned: PlannedPage, references: OutlineReferences, session: inout ImportSession) async throws {
        var dialect = RoamMarkdown(references: references)
        var frontMatter = FrontMatter()
        ImportSession.keepTitle(planned.title, of: planned.path, in: &frontMatter)
        var children = page["children"]?.elements ?? []
        if let created = milliseconds(page["create-time"]).flatMap({ session.dateTime(secondsSince1970: $0 / 1000) }) { frontMatter.set("created", to: created) }
        if let updated = newestEdit(of: page).flatMap({ session.dateTime(secondsSince1970: $0 / 1000) }) { frontMatter.set("updated", to: updated) }
        // The attributes a page starts with are its properties. One further down, or with blocks under it, stays in the text.
        while let first = children.first, (first["children"]?.elements ?? []).isEmpty, let text = first["string"]?.string, !text.contains("\n"),
            first["uid"]?.string.map({ references.blocks[$0] == nil }) ?? true,
            let property = OutlineProperty.read(text, allowsSpaces: true)
        {
            OutlineReferences.set(property.name, written: property.value, converted: MarkdownRewriter.rewriteLine(property.value, with: &dialect),
                                  in: &frontMatter, session: &session)
            children.removeFirst()
        }
        let isNumbered = isNumbered(page)
        let items = children.map { item(of: $0, isNumbered: isNumbered, references: references, dialect: &dialect) }
        try await session.writeNote(frontMatter, body: OutlineWriter.markdown(for: items), at: planned.path)
        session.record(dialect.findings, at: planned.path)
    }

    private static func milliseconds(_ value: JSONValue?) -> Int64? {
        (value?.numberText ?? value?.string).flatMap { Int64($0.prefix(while: { $0 != "." })) }.flatMap { $0 > 0 ? $0 : nil }
    }

    /// The time of the last edit of a page or of any block in it.
    private static func newestEdit(of block: JSONValue) -> Int64? {
        var newest = milliseconds(block["edit-time"])
        for child in block["children"]?.elements ?? [] {
            if let edited = newestEdit(of: child) { newest = max(newest ?? edited, edited) }
        }
        return newest
    }

    private static func isNumbered(_ block: JSONValue) -> Bool {
        for name in ["view-type", "children-view-type", ":children/view-type"] {
            if let type = block[name]?.string, type.contains(text: "number") { return true }
        }
        return false
    }

    private static func item(of block: JSONValue, isNumbered: Bool, references: OutlineReferences, dialect: inout RoamMarkdown) -> OutlineItem {
        var text = ExportText.withLineFeeds(block["string"]?.string ?? "")
        var children = block["children"]?.elements ?? []
        var item = OutlineItem(text: "", isNumbered: isNumbered)
        for (mark, isDone) in [("{{[[TODO]]}}", false), ("{{[[DONE]]}}", true), ("{{TODO}}", false), ("{{DONE}}", true)] where text.hasPrefix(mark) {
            item.checkbox = isDone
            text = String(text.dropFirst(mark.count)).trimmingSpaces()
            break
        }
        if let identifier = block["uid"]?.string, references.blocks[identifier] != nil { item.identifier = OutlineReferences.blockIdentifier(identifier) }
        let component = text.trimmingSpaces().lowercased()
        if component == "{{[[table]]}}" || component == "{{table}}", !children.isEmpty {
            item.text = table(children, dialect: &dialect)
            return item
        }
        if text.hasPrefix(":hiccup") {
            item.text = RoamMarkdown.code(text.split(separator: "\n").joined(separator: " "))
            dialect.noteHiccup()
        } else {
            item.text = MarkdownRewriter.rewrite(withWholeFences(text), with: &dialect)
        }
        if let heading = block["heading"]?.integer, (1...6).contains(heading), !item.text.contains("\n"), !item.text.isEmpty {
            item.text = String(repeating: "#", count: heading) + " " + item.text
        }
        let childrenNumbered = RoamImporter.isNumbered(block)
        // A block without text that only holds others, as an empty line does, keeps its place.
        while let last = children.last, (last["string"]?.string ?? "").isEmpty, (last["children"]?.elements ?? []).isEmpty { children.removeLast() }
        item.children = children.map { RoamImporter.item(of: $0, isNumbered: childrenNumbered, references: references, dialect: &dialect) }
        return item
    }

    /// `text` with the fences of its code blocks on lines of their own: Roam ends a code block right after its last line.
    static func withWholeFences(_ text: String) -> String {
        let pieces = text.pieces(separatedBy: "```")
        guard pieces.count >= 3 else { return text }
        var result = pieces[0]
        for (index, piece) in pieces.enumerated().dropFirst() {
            if index % 2 == 1, index + 1 < pieces.count {
                if !result.isEmpty, !result.hasSuffix("\n") { result += "\n" }
                // Code on the fence's own line is inline code written with three backticks.
                result += "```" + (piece.contains("\n") ? piece : "\n" + piece)
                if !result.hasSuffix("\n") { result += "\n" }
                result += "```"
            } else {
                if index % 2 == 1 { result += "```" }
                if index % 2 == 0, !piece.isEmpty, !piece.hasPrefix("\n") { result += "\n" }
                result += piece
            }
        }
        return result
    }

    /// Roam's table: a block a row, its cells each nested in the one before.
    private static func table(_ rows: [JSONValue], dialect: inout RoamMarkdown) -> String {
        var written: [[String]] = []
        for row in rows {
            var cells: [String] = []
            var cell: JSONValue? = row
            while let current = cell {
                let text = MarkdownRewriter.rewriteLine((current["string"]?.string ?? "").split(separator: "\n").joined(separator: "<br>"), with: &dialect)
                cells.append(TableText.cell(text))
                let next = current["children"]?.elements ?? []
                if next.count > 1 { dialect.noteWideTable() }
                cell = next.first
            }
            written.append(cells)
        }
        return TableText.markdown(written)
    }
}

/// Tables of cells that are Markdown already.
enum TableText {
    /// `text` as a cell: the bars in it, those of a link's label too, escaped.
    static func cell(_ text: String) -> String {
        var result = ""
        var isEscaped = false
        for character in text {
            if character == "|", !isEscaped { result.append("\\") }
            result.append(character)
            isEscaped = character == "\\" && !isEscaped
        }
        return result
    }

    /// The table of `rows`, the first its header.
    static func markdown(_ rows: [[String]]) -> String {
        let width = rows.map { row in row.count }.max() ?? 0
        guard width > 0 else { return "" }
        func line(_ cells: [String]) -> String {
            "| " + (cells + [String](repeating: "", count: width - cells.count)).joined(separator: " | ") + " |"
        }
        return ([line(rows[0]), line([String](repeating: "---", count: width))] + rows.dropFirst().map(line)).joined(separator: "\n")
    }
}

extension RoamMarkdown {
    mutating func noteHiccup() {
        add(.simplified, "HTML written in Roam's Hiccup form was kept as code")
    }

    mutating func noteWideTable() {
        add(.leftOut, "a table's cell held several blocks inside it: the first was taken as the next cell, the others were left out")
    }
}
