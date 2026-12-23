/**
 * File: LogseqImporter.swift
 * --------------------------
 * Layer: Note apps
 * Description: Imports a Logseq graph's folder into a vault: pages, journals as daily notes, namespaces as folders, page
 *              properties, blocks as lists with their tasks and references, and the files of its assets.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import ImporterCore

/// Imports the folder of a Logseq graph kept as Markdown files: `pages`, `journals`, `assets` and `logseq/config.edn`.
///
/// Logseq names a page `a/b` by the file `a___b.md`, older versions by `a%2Fb.md` or by a `title::` property, and a
/// journal page by its day, `2023_01_05.md`. Graphs kept as Org files, or in Logseq's newer database, are not read.
public enum LogseqImporter {
    private struct PlannedPage {
        var file: ExportFile
        var title: String
        var path: VaultPath
    }

    /// Imports the graph in `tree` into `destination`.
    public static func importExport(_ tree: ExportFileTree, into destination: any ImportDestination,
                                    options: AppImportOptions) async throws -> AppImportResult {
        let root = rootFolder(of: tree)
        var session = try await ImportSession(format: "Logseq", tree: tree, destination: destination, options: options)
        var pageFiles: [ExportFile] = []
        var assets: [(key: String, file: ExportFile)] = []
        var settings = 0
        for file in tree.files {
            guard file.pathComponents.starts(with: root) else {
                session.record(.leftOut, at: nil, "\(file.origin) is outside the graph's folder and was not imported.")
                continue
            }
            let inside = Array(file.pathComponents.dropFirst(root.count))
            let name = file.name.lowercased()
            if inside.count > 1 && inside[0] == "logseq" || inside[0].hasPrefix(".") {
                settings += 1
            } else if inside.count > 1, inside[0].lowercased() == "assets" {
                assets.append((ExportPaths.key(inside), file.relocated(to: inside)))
            } else if name.hasSuffix(".md") || name.hasSuffix(".markdown") {
                pageFiles.append(file.relocated(to: inside))
            } else if name.hasSuffix(".org") {
                session.record(.leftOut, at: nil, "\(file.origin) is an Org page, which is not read: only Markdown pages are.")
            } else {
                session.record(.leftOut, at: nil, "\(file.origin) is no Markdown page and no asset (a whiteboard, a drawing or another file) and was not imported.")
            }
        }
        guard !pageFiles.isEmpty else {
            throw AppImportError.nothingToImport(format: "Logseq", hint: "Choose the graph's own folder, the one holding the folders pages, journals and logseq.")
        }
        if settings > 0 { session.recordOnce(.leftOut, "Logseq's settings and backups (its folder logseq) were not imported") }

        var pages: [PlannedPage] = []
        var aliases: [(name: String, page: Int)] = []
        var blocks: [String: (page: Int, text: String)] = [:]
        var referred: Set<String> = []
        for file in pageFiles where !session.isCancelled() {
            do {
                let page = LogseqPage(ExportText(try await file.contents(maximumSize: 64 * 1_048_576)).text)
                let title = title(of: page, file: file)
                let path = try await claim(title, isJournal: file.pathComponents.first == "journals", session: &session)
                for alias in OutlineReferences.names(in: page.property("alias") ?? page.property("aliases") ?? "") { aliases.append((alias, pages.count)) }
                collect(page, number: pages.count, blocks: &blocks, referred: &referred)
                pages.append(PlannedPage(file: file, title: title, path: path))
            } catch let error as ImportDestinationError {
                throw error
            } catch {
                session.record(.failed, at: nil, "\(file.origin) could not be read: \(ImportReport.text(describing: error)).")
            }
        }
        var files: [String: String] = [:]
        var assetPaths: [VaultPath] = []
        for (_, file) in assets { assetPaths.append(try await session.claimAttachment(named: file.name)) }
        for (index, asset) in assets.enumerated() { files[asset.key] = session.linkTarget(of: assetPaths[index]) }

        var references = OutlineReferences()
        for page in pages { references.addPage(titled: page.title, target: session.linkTarget(of: page.path)) }
        for (name, page) in aliases { references.addPage(titled: name, target: session.linkTarget(of: pages[page].path)) }
        for identifier in referred {
            guard let (page, text) = blocks[identifier] else { continue }
            references.blocks[identifier] = OutlineReferences.Block(target: session.linkTarget(of: pages[page].path) + "#^" + identifier,
                                                                    text: text.isEmpty ? pages[page].title : text)
        }
        for (index, page) in pages.enumerated() {
            if session.isCancelled() { break }
            do {
                try await write(page, references: references, files: files, session: &session)
            } catch {
                session.record(.failed, at: page.path, "the note could not be imported: \(ImportReport.text(describing: error)).")
            }
            session.options.progress?(index + 1, pages.count)
        }
        for (index, asset) in assets.enumerated() where !session.isCancelled() { await session.copy(asset.file, to: assetPaths[index]) }
        return try await session.finish()
    }

    /// The folder of the export that is the graph's: the one holding `logseq/config.edn`, else the one holding `pages` or
    /// `journals`.
    static func rootFolder(of tree: ExportFileTree) -> [String] {
        for file in tree.files where file.name == "config.edn" && file.pathComponents.dropLast().last == "logseq" {
            return Array(file.pathComponents.dropLast(2))
        }
        for file in tree.files {
            if let index = file.pathComponents.dropLast().firstIndex(where: { $0 == "pages" || $0 == "journals" }) { return Array(file.pathComponents[..<index]) }
        }
        return []
    }

    /// A page's title: its `title::` property, else its file's name with the signs Logseq writes for a slash.
    private static func title(of page: LogseqPage, file: ExportFile) -> String {
        if let title = page.property("title"), !title.isEmpty { return title }
        let stem = file.name.lastIndex(of: ".").map { String(file.name[..<$0]) } ?? file.name
        let decoded = stem.replacingEvery("___", with: "/")
        return decoded.percentDecoded ?? decoded
    }

    private static func claim(_ title: String, isJournal: Bool, session: inout ImportSession) async throws -> VaultPath {
        if isJournal || DailyNoteTitle.date(ofTitle: title) != nil, let day = DailyNoteTitle.date(ofTitle: title) {
            return try await session.claimNote(titled: day, in: session.folder(named: "Daily notes", in: session.root))
        }
        var folder = session.root
        let names = title.split(separator: "/").map(String.init).filter { !$0.trimmingSpaces().isEmpty }
        for name in names.dropLast().prefix(20) { folder = session.folder(named: name, in: folder) }
        return try await session.claimNote(titled: names.last ?? title, in: folder)
    }

    private static func collect(_ page: LogseqPage, number: Int, blocks: inout [String: (page: Int, text: String)], referred: inout Set<String>) {
        func references(in text: String) {
            guard text.contains(text: "((") else { return }
            for piece in text.pieces(separatedBy: "((").dropFirst() {
                let identifier = piece.prefix(while: { $0 != ")" }).lowercased()
                if LogseqMarkdown.isIdentifier(identifier) { referred.insert(identifier) }
            }
        }
        for (_, value) in page.properties { references(in: value) }
        for part in page.parts {
            if case .text(let lines) = part { for line in lines { references(in: line) } }
        }
        page.forEachBlock { block in
            for line in block.lines { references(in: line) }
            for (_, value) in block.properties { references(in: value) }
            if let identifier = block.property("id")?.lowercased(), LogseqMarkdown.isIdentifier(identifier), blocks[identifier] == nil {
                blocks[identifier] = (number, OutlineReferences.plainText(LogseqMarkdown.withoutMarker(block.lines.first ?? "")))
            }
        }
    }

    /// Properties that say how Logseq shows a page or block, and nothing of the note.
    private static func isDisplayOnly(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return lowered.hasPrefix("logseq.") || lowered.hasPrefix("query-") || lowered.hasPrefix(".v-") || lowered.hasPrefix("ls-")
            || ["collapsed", "filters", "background-color", "heading", "id", "title"].contains(lowered)
    }

    private static func write(_ planned: PlannedPage, references: OutlineReferences, files: [String: String], session: inout ImportSession) async throws {
        let text = ExportText(try await planned.file.contents(maximumSize: 64 * 1_048_576))
        let page = LogseqPage(text.text)
        var dialect = LogseqMarkdown(references: references, files: files, folder: Array(planned.file.pathComponents.dropLast()))
        if let finding = text.finding { dialect.add(.simplified, finding) }
        if page.isTooDeep { dialect.add(.simplified, "blocks nested more than \(LogseqPage.maximumDepth) deep were kept at that level") }
        var frontMatter = FrontMatter()
        // A namespace's part of the title is the note's folder.
        let isDay = DailyNoteTitle.date(ofTitle: planned.title) != nil
        let ownTitle = isDay ? planned.title : planned.title.split(separator: "/").last.map(String.init) ?? planned.title
        if !(isDay && DailyNoteTitle.date(ofTitle: planned.title) == String(planned.path.name.dropLast(3)) && !planned.title.contains(",")) {
            ImportSession.keepTitle(ownTitle, of: planned.path, in: &frontMatter)
        }
        for (name, value) in page.properties {
            if isDisplayOnly(name) {
                if !["title", "id", "collapsed"].contains(name.lowercased()) { noteDisplayProperty(&dialect) }
                continue
            }
            OutlineReferences.set(name, written: value, converted: MarkdownRewriter.rewriteLine(value, with: &dialect), in: &frontMatter, session: &session)
        }
        var sections: [String] = []
        for part in page.parts {
            switch part {
            case .text(let lines): sections.append(MarkdownRewriter.rewrite(lines.joined(separator: "\n"), with: &dialect) + "\n")
            case .blocks(let blocks):
                sections.append(OutlineWriter.markdown(for: blocks.map { item(of: $0, references: references, dialect: &dialect) }))
            }
        }
        try await session.writeNote(frontMatter, keeping: page.header, body: sections.filter { !$0.isEmpty }.joined(separator: "\n"), at: planned.path)
        session.record(dialect.findings, at: planned.path)
    }

    private static func noteDisplayProperty(_ dialect: inout LogseqMarkdown) {
        dialect.add(.simplified, "properties that only say how Logseq shows a page or block (colors, filters, query columns) were left out")
    }

    private static func item(of block: LogseqBlock, references: OutlineReferences, dialect: inout LogseqMarkdown) -> OutlineItem {
        let (text, checkbox) = dialect.block(block)
        var item = OutlineItem(text: text, checkbox: checkbox)
        item.isNumbered = block.property("logseq.order-list-type") == "number"
        if let identifier = block.property("id")?.lowercased(), references.blocks[identifier] != nil { item.identifier = identifier }
        for (name, value) in block.properties {
            if isDisplayOnly(name) {
                if !["id", "collapsed", "heading", "logseq.order-list-type"].contains(name.lowercased()) { noteDisplayProperty(&dialect) }
                continue
            }
            // The property of a block stays in its text, in the form it has in Logseq and in Dataview.
            item.text += (item.text.isEmpty ? "" : "\n") + name + ":: " + MarkdownRewriter.rewriteLine(value, with: &dialect)
        }
        item.children = block.children.map { LogseqImporter.item(of: $0, references: references, dialect: &dialect) }
        return item
    }
}
