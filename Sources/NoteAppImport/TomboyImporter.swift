/**
 * File: TomboyImporter.swift
 * --------------------------
 * Layer: Note apps
 * Description: Imports the notes of Tomboy and Gnote, an XML file a note, into a vault: styles, lists, links between
 *              notes, notebooks as folders, tags and dates.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import ImporterCore

/// Imports the `.note` files of Tomboy and of Gnote, which keeps the same ones.
///
/// The file's outline (title, text, dates, tags) is described on GNOME's wiki; the elements inside the text (`bold`,
/// `size:huge`, `link:internal`, `list`) are named as the notes hold them, and an unknown one gives its text.
public enum TomboyImporter {
    private struct PlannedNote {
        var file: ExportFile
        var title: String
        var path: VaultPath
    }

    /// Imports the notes in `tree` into `destination`.
    public static func importExport(_ tree: ExportFileTree, into destination: any ImportDestination,
                                    options: AppImportOptions) async throws -> AppImportResult {
        let files = newest(of: tree.files.filter { $0.name.lowercased().hasSuffix(".note") && !$0.pathComponents.dropLast().contains("Backup") })
        guard !files.isEmpty else {
            throw AppImportError.nothingToImport(format: "Tomboy", hint: "Choose the folder Tomboy keeps its notes in, or a .zip of its .note files.")
        }
        var session = try await ImportSession(format: "Tomboy", tree: tree, destination: destination, options: options)
        let backups = tree.files.filter { $0.pathComponents.dropLast().contains("Backup") }.count
        if backups > 0 { session.record(.leftOut, at: nil, "not imported: \(counted(backups, "file")) of Tomboy's own Backup folder (earlier and deleted notes).") }
        var notes: [PlannedNote] = []
        for file in files where !session.isCancelled() {
            do {
                let (document, _) = try await read(file)
                guard let content = document.firstElement(where: { $0.tagName == "note-content" }) else {
                    session.record(.failed, at: nil, "\(file.origin) holds no text of a Tomboy note.")
                    continue
                }
                let tags = noteTags(of: document)
                let written = element("title", of: document)
                let title = written.isEmpty ? PlainText.title(from: content.textContent) ?? VaultFileName.untitledStem : written
                if tags.contains("system:template") {
                    session.record(.leftOut, at: nil, "the template “\(title)” was not imported.")
                    continue
                }
                let notebook = tags.first(where: { $0.hasPrefix("system:notebook:") }).map { String($0.dropFirst("system:notebook:".count)) }
                let folder = notebook.map { session.folder(named: $0, in: session.root) } ?? session.root
                notes.append(PlannedNote(file: file, title: title, path: try await session.claimNote(titled: title, in: folder)))
            } catch let error as ImportDestinationError {
                throw error
            } catch {
                session.record(.failed, at: nil, "\(file.origin) could not be read: \(ImportReport.text(describing: error)).")
            }
        }
        var targets: [String: String] = [:]
        for note in notes where targets[note.title.lowercased()] == nil { targets[note.title.lowercased()] = session.linkTarget(of: note.path) }
        for (index, note) in notes.enumerated() {
            if session.isCancelled() { break }
            do {
                try await write(note, targets: targets, session: &session)
            } catch {
                session.record(.failed, at: note.path, "the note could not be imported: \(ImportReport.text(describing: error)).")
            }
            session.options.progress?(index + 1, notes.count)
        }
        return try await session.finish()
    }

    /// One file a note: a folder Tomboy synchronizes with holds a note once for each time it changed, in a folder named
    /// by the number of the synchronization.
    private static func newest(of files: [ExportFile]) -> [ExportFile] {
        var indices: [String: Int] = [:]
        var result: [ExportFile] = []
        func revision(_ file: ExportFile) -> Int { file.pathComponents.dropLast().last.flatMap { Int($0) } ?? 0 }
        for file in files {
            if let index = indices[file.name] {
                if revision(file) > revision(result[index]) { result[index] = file }
            } else {
                indices[file.name] = result.count
                result.append(file)
            }
        }
        return result
    }

    private static func read(_ file: ExportFile) async throws -> (document: HTMLDocument, finding: String?) {
        let text = ExportText(try await file.contents(maximumSize: 64 * 1_048_576))
        return (HTMLDocument(text.text, maximumDepth: HTMLContentReader<NoReferences>.maximumDepth), text.finding)
    }

    private static func element(_ name: String, of document: HTMLDocument) -> String {
        document.firstElement(where: { $0.tagName == name })?.textContent.trimmingSpacesAndLineBreaks() ?? ""
    }

    private static func noteTags(of document: HTMLDocument) -> [String] {
        document.root.descendants(where: { $0.tagName == "tag" }).map { $0.textContent.trimmingSpacesAndLineBreaks() }
    }

    private static func write(_ planned: PlannedNote, targets: [String: String], session: inout ImportSession) async throws {
        let (document, finding) = try await read(planned.file)
        guard let content = document.firstElement(where: { $0.tagName == "note-content" }) else { return }
        var frontMatter = FrontMatter()
        ImportSession.keepTitle(planned.title, of: planned.path, in: &frontMatter)
        let tags = session.tags(noteTags(of: document).filter { !$0.hasPrefix("system:") })
        if !tags.isEmpty { frontMatter.set("tags", to: .list(tags)) }
        if let created = session.dateTime(iso8601: element("create-date", of: document)) { frontMatter.set("created", to: created) }
        if let updated = session.dateTime(iso8601: element("last-change-date", of: document)) { frontMatter.set("updated", to: updated) }
        var reader = TomboyTextReader(targets: targets)
        let blocks = reader.blocks(of: content, title: planned.title)
        try await session.writeNote(frontMatter, body: MarkdownWriter.markdown(for: blocks), at: planned.path)
        if let finding { reader.findings.add(.simplified, finding) }
        session.record(reader.findings, at: planned.path)
    }
}

/// Reads the text of a Tomboy note, where a line end ends a line and an empty line parts two paragraphs.
private struct TomboyTextReader {
    let targets: [String: String]
    var findings = ReaderFindings()

    init(targets: [String: String]) {
        self.targets = targets
    }

    private enum Line {
        case inlines([MarkdownInline], size: Int?, isCode: Bool)
        case list([MarkdownListItem])
    }

    /// A style and how it is written.
    private static let styles: Set<String> = ["bold", "italic", "strikethrough", "highlight", "underline", "monospace"]

    mutating func blocks(of content: HTMLNode, title: String) -> [MarkdownBlock] {
        var lines: [Line] = [.inlines([], size: nil, isCode: false)]
        read(content.children, styles: [], into: &lines)
        // The first line is the title, which the note's name shows.
        if case .inlines(let first, _, _)? = lines.first, MarkdownInlineNormalizer.plainText(of: first).trimmingSpaces() == title.trimmingSpaces() { lines.removeFirst() }
        var blocks: [MarkdownBlock] = []
        var paragraph: [MarkdownInline] = []
        var code: [String] = []
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph)) }
            if code.count == 1 { blocks.append(.paragraph([.code(code[0])])) }
            if code.count > 1 { blocks.append(.codeBlock(language: "", code: code.joined(separator: "\n"))) }
            paragraph = []
            code = []
        }
        for line in lines {
            switch line {
            case .list(let items):
                flush()
                blocks.append(.bulletList(items))
            case .inlines(let inlines, let size, let isCode):
                if MarkdownInlineNormalizer.isBlank(inlines) {
                    flush()
                } else if let size, size > 0 {
                    flush()
                    blocks.append(.heading(level: size == 2 ? 1 : 2, inlines))
                } else if isCode {
                    if !paragraph.isEmpty { flush() }
                    code.append(MarkdownInlineNormalizer.plainText(of: inlines))
                } else {
                    if !code.isEmpty { flush() }
                    paragraph += (paragraph.isEmpty ? [] : [.lineBreak]) + inlines
                }
            }
        }
        flush()
        return blocks
    }

    private mutating func read(_ nodes: [HTMLNode], styles: [String], into lines: inout [Line]) {
        for node in nodes {
            guard let tag = node.tagName else {
                for (index, piece) in (node.text ?? "").split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                    if index > 0 { lines.append(.inlines([], size: nil, isCode: false)) }
                    if !piece.isEmpty { append([.text(String(piece))], styles: styles, to: &lines) }
                }
                continue
            }
            switch tag {
            case "list":
                let items = node.elementChildren.filter { $0.tagName == "list-item" }.map { item($0) }
                if !items.isEmpty { lines.append(.list(items)) }
                lines.append(.inlines([], size: nil, isCode: false))
            case "link:internal", "link:broken":
                let title = node.textContent
                if let target = targets[title.trimmingSpaces().lowercased()] {
                    append([.wikiLink(target: target, label: title == target ? nil : title, isEmbed: false)], styles: styles, to: &lines)
                } else {
                    append([.text(title)], styles: styles, to: &lines)
                }
            case "link:url":
                let address = node.textContent.trimmingSpaces()
                if WebAddress(address) != nil || address.lowercased().hasPrefix("mailto:") {
                    append([.link(destination: address, label: [.text(address)])], styles: styles, to: &lines)
                } else {
                    append([.text(node.textContent)], styles: styles, to: &lines)
                }
            case "size:small":
                findings.add(.simplified, "small text has the size of the text around it, as Markdown has no smaller one")
                read(node.children, styles: styles, into: &lines)
            default:
                read(node.children, styles: TomboyTextReader.styles.contains(tag) || tag == "size:large" || tag == "size:huge" ? styles + [tag] : styles, into: &lines)
            }
        }
    }

    /// Adds `inlines` in `styles` to the last line. A line keeps its size, and is code, only when all of it is.
    private func append(_ inlines: [MarkdownInline], styles: [String], to lines: inout [Line]) {
        let size = styles.contains("size:huge") ? 2 : styles.contains("size:large") ? 1 : nil
        let isCode = styles.contains("monospace")
        var styled = inlines
        if isCode, case .text(let text)? = inlines.first { styled = [.code(text)] }
        for style in styles.reversed() {
            switch style {
            case "bold": styled = [.strong(styled)]
            case "italic": styled = [.emphasis(styled)]
            case "strikethrough": styled = [.strikethrough(styled)]
            case "highlight": styled = [.highlight(styled)]
            case "underline": styled = [.underline(styled)]
            default: break
            }
        }
        if case .inlines(let current, let lineSize, let lineIsCode)? = lines.last {
            let isBlank = MarkdownInlineNormalizer.isBlank(current)
            let isSpace = MarkdownInlineNormalizer.isBlank(styled)
            lines[lines.count - 1] = .inlines(current + styled, size: isBlank ? size : isSpace || lineSize == size ? lineSize : nil,
                                              isCode: isBlank ? isCode : lineIsCode && (isCode || isSpace))
        } else {
            lines.append(.inlines(styled, size: size, isCode: isCode))
        }
    }

    private mutating func item(_ node: HTMLNode) -> MarkdownListItem {
        var lines: [Line] = [.inlines([], size: nil, isCode: false)]
        read(node.children, styles: [], into: &lines)
        var blocks: [MarkdownBlock] = []
        var paragraph: [MarkdownInline] = []
        for line in lines {
            switch line {
            case .list(let items):
                if !paragraph.isEmpty { blocks.append(.paragraph(paragraph)) }
                paragraph = []
                blocks.append(.bulletList(items))
            case .inlines(let inlines, _, _):
                if !MarkdownInlineNormalizer.isBlank(inlines) { paragraph += (paragraph.isEmpty ? [] : [.lineBreak]) + inlines }
            }
        }
        if !paragraph.isEmpty { blocks.append(.paragraph(paragraph)) }
        return MarkdownListItem(blocks: blocks)
    }
}
