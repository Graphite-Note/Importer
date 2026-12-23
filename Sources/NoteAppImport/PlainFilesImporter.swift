/**
 * File: PlainFilesImporter.swift
 * ------------------------------
 * Layer: Note apps
 * Description: Imports folders of Markdown, HTML or CSV files into a vault: the folders kept, names made safe, links
 *              that a changed name would break rewritten, web pages as notes, tables as a base over a folder of notes,
 *              and every other file copied.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import ImporterCore

/// Imports files that belong to no app: a folder of Markdown notes, saved web pages, CSV tables.
public enum PlainFilesImporter {
    /// What the files are taken for, which decides those that become notes: a web page in a folder of Markdown notes is a
    /// file a note links to, and so is a table.
    public enum Kind: Equatable, Sendable {
        /// Markdown files become notes, every other file is copied.
        case markdown
        /// HTML and Markdown files become notes, every other file is copied.
        case html
        /// CSV files become bases, HTML and Markdown files notes, every other file is copied.
        case csv
    }

    /// A file that becomes a note, and where.
    private struct PlannedNote {
        var file: ExportFile
        var isHTML: Bool
        var path: VaultPath
    }

    /// What browsers save beside a page and what no note shows.
    private static let pageParts: Set<String> = ["css", "js", "mjs", "map", "woff", "woff2", "ttf", "eot"]

    /// Imports the files of `tree` into `destination`.
    public static func importExport(_ tree: ExportFileTree, kind: Kind, into destination: any ImportDestination,
                                    options: AppImportOptions) async throws -> AppImportResult {
        let format = kind == .markdown ? "Markdown" : kind == .html ? "HTML" : "CSV"
        let (files, wrapper) = withoutWrappingFolder(tree.files)
        guard files.contains(where: { isNote($0, kind: kind) || kind == .csv && isTable($0) }) else {
            throw AppImportError.nothingToImport(format: "the kind \(format)", hint: "Choose a folder, a .zip or files holding \(format) files.")
        }
        var session = try await ImportSession(format: format, tree: tree, destination: destination, options: options)
        var notes: [PlannedNote] = []
        var tables: [ExportFile] = []
        var others: [(file: ExportFile, path: VaultPath)] = []
        var hidden: [String: Int] = [:]
        var parts = 0
        var map = PlainFileMap(wrapper: wrapper)
        for file in files {
            if let folder = file.pathComponents.first(where: { $0.hasPrefix(".") }) {
                hidden[folder, default: 0] += 1
                continue
            }
            let folder = self.folder(of: file, session: session)
            if isNote(file, kind: kind) {
                let path = try await session.claimNote(titled: stem(of: file), in: folder)
                notes.append(PlannedNote(file: file, isHTML: isHTML(file), path: path))
                map.add(file, at: path)
            } else if kind == .csv, isTable(file) {
                tables.append(file)
            } else if kind != .markdown, pageParts.contains(pathExtension(of: file)) {
                parts += 1
            } else {
                let path = try await session.claimAttachment(named: file.name, in: folder)
                others.append((file, path))
                map.add(file, at: path)
            }
        }
        for (folder, count) in hidden.sorted(by: { $0.key < $1.key }) {
            session.record(.leftOut, at: nil, "\(folder) was not imported: a name that starts with a dot is an app's own (\(counted(count, "file")))")
        }
        if parts > 0 { session.record(.leftOut, at: nil, "not imported: \(counted(parts, "style sheet, script or font")) of web pages.") }

        map.settle(session)
        let total = notes.count + tables.count
        for (index, note) in notes.enumerated() {
            if session.isCancelled() { break }
            await write(note, map: map, session: &session)
            session.options.progress?(index + 1, total)
        }
        for (index, table) in tables.enumerated() {
            if session.isCancelled() { break }
            try await CSVFolderWriter.write(table, in: folder(of: table, session: session), session: &session)
            session.options.progress?(notes.count + index + 1, total)
        }
        for (file, path) in others where !session.isCancelled() { await session.copy(file, to: path) }
        return try await session.finish()
    }

    /// `files` without the folders that hold them all, which zips and exports wrap everything in, and those folders.
    private static func withoutWrappingFolder(_ files: [ExportFile]) -> (files: [ExportFile], wrapper: [String]) {
        guard let first = files.first else { return ([], []) }
        var common = Array(first.pathComponents.dropLast())
        for file in files {
            let folders = file.pathComponents.dropLast()
            var length = 0
            for (left, right) in zip(common, folders) {
                if left != right { break }
                length += 1
            }
            common = Array(common.prefix(length))
        }
        return (common.isEmpty ? files : files.map { $0.relocated(to: Array($0.pathComponents.dropFirst(common.count))) }, common)
    }

    static func pathExtension(of file: ExportFile) -> String {
        file.name.lastIndex(of: ".").map { file.name[file.name.index(after: $0)...].lowercased() } ?? ""
    }

    static func stem(of file: ExportFile) -> String {
        guard let dot = file.name.lastIndex(of: "."), dot != file.name.startIndex else { return file.name }
        return String(file.name[..<dot])
    }

    private static func isHTML(_ file: ExportFile) -> Bool {
        ["html", "htm", "xhtml"].contains(pathExtension(of: file))
    }

    private static func isTable(_ file: ExportFile) -> Bool {
        ["csv", "tsv"].contains(pathExtension(of: file))
    }

    private static func isNote(_ file: ExportFile, kind: Kind) -> Bool {
        ["md", "markdown", "mdown", "mkd"].contains(pathExtension(of: file)) || kind != .markdown && isHTML(file)
    }

    private static func folder(of file: ExportFile, session: ImportSession) -> VaultPath {
        file.pathComponents.dropLast().reduce(session.root) { session.folder(named: $1, in: $0) }
    }

    private static func write(_ note: PlannedNote, map: PlainFileMap, session: inout ImportSession) async {
        var findings = ReaderFindings()
        do {
            let text = ExportText(try await note.file.contents(maximumSize: 64 * 1_048_576))
            if let finding = text.finding { findings.add(.simplified, finding) }
            if note.isHTML {
                try await writePage(text.text, of: note, map: map, findings: &findings, session: &session)
            } else {
                var dialect = PlainMarkdown(map: map, folder: Array(note.file.pathComponents.dropLast()), path: note.path)
                let (lines, body) = NoteHeader.split(text.text)
                let written = MarkdownRewriter.rewrite(body, with: &dialect)
                findings.add(dialect.findings)
                var frontMatter = FrontMatter()
                let ownName = stem(of: note.file)
                if VaultFileName.stem(forTitle: ownName) != ownName { ImportSession.keepTitle(ownName, of: note.path, in: &frontMatter) }
                try await session.writeNote(frontMatter, keeping: lines, body: written, at: note.path)
            }
        } catch {
            findings.add(.failed, "the note could not be imported: \(ImportReport.text(describing: error))")
        }
        session.record(findings, at: note.path)
    }

    /// Writes a web page as a note: its title and what its head says of it as properties, the pictures it holds inside
    /// itself as files.
    private static func writePage(_ html: String, of note: PlannedNote, map: PlainFileMap, findings: inout ReaderFindings,
                                  session: inout ImportSession) async throws {
        let document = HTMLDocument(html, maximumDepth: HTMLContentReader<PlainPageResolver>.maximumDepth, closesImpliedElements: true)
        var frontMatter = FrontMatter()
        let title = document.firstElement(where: { $0.tagName == "title" })?.textContent ?? ""
        ImportSession.keepTitle(title, of: note.path, in: &frontMatter)
        for meta in document.root.descendants(where: { $0.tagName == "meta" }) {
            let name = (meta.attributes["name"] ?? meta.attributes["property"] ?? "").lowercased()
            let content = meta.attributes["content"]?.trimmingSpacesAndLineBreaks() ?? ""
            guard !content.isEmpty else { continue }
            switch name {
            case "author", "description": if frontMatter[name] == nil { frontMatter.set(name, to: .text(content)) }
            case "keywords":
                let tags = session.tags(content.split(separator: ",").map(String.init))
                if !tags.isEmpty { frontMatter.set("tags", to: .list(tags)) }
            case "article:published_time", "date", "created":
                if let date = session.dateTime(iso8601: content) { frontMatter.set("created", to: date) }
            case "article:modified_time", "modified":
                if let date = session.dateTime(iso8601: content) { frontMatter.set("updated", to: date) }
            default: break
            }
        }
        if let address = document.firstElement(where: { $0.tagName == "link" && $0.attributes["rel"]?.lowercased() == "canonical" })?.attributes["href"],
            WebAddress(address) != nil
        {
            frontMatter.set("source", to: .text(address))
        }

        var resolver = PlainPageResolver(map: map, folder: Array(note.file.pathComponents.dropLast()))
        for picture in document.root.descendants(where: { $0.attributes["src"]?.prefix(5).lowercased() == "data:" }) {
            guard let address = picture.attributes["src"], resolver.heldFiles[address] == nil else { continue }
            guard let (mediaType, bytes) = MediaType.contents(ofDataAddress: address) else {
                findings.add(.leftOut, "a picture written inside the page is damaged and was left out")
                continue
            }
            let name = "\(note.path.name.dropLast(3)) picture.\(MediaType.pathExtension(of: mediaType))"
            let path = try await session.claimAttachment(named: name)
            try await session.writeAttachment(bytes, at: path)
            // The whole path: other links were settled before this file had its name.
            resolver.heldFiles[address] = path.description
        }
        var reader = HTMLContentReader(resolver: resolver)
        let blocks = reader.blocks(of: document.firstElement(where: { $0.tagName == "body" }) ?? document.root)
        findings.add(reader.findings)
        try await session.writeNote(frontMatter, body: MarkdownWriter.markdown(for: blocks), at: note.path)
    }
}

/// Where the files of a folder go in the vault.
struct PlainFileMap {
    struct Place {
        var original: [String]
        var path: VaultPath
        var target = ""
    }

    /// The folders around the whole export, which links written from further up name.
    let wrapper: [String]
    private(set) var places: [String: Place] = [:]
    /// The files of each name, by the name a wiki link gives them.
    private var byName: [String: [String]] = [:]

    init(wrapper: [String]) {
        self.wrapper = wrapper
    }

    mutating func add(_ file: ExportFile, at path: VaultPath) {
        let key = ExportPaths.key(file.pathComponents)
        places[key] = Place(original: file.pathComponents, path: path)
        byName[file.name.lowercased(), default: []].append(key)
        if path.name.hasSuffix(".md") { byName[PlainFilesImporter.stem(of: file).lowercased(), default: []].append(key) }
    }

    /// Gives every file its link target, once all have their names.
    mutating func settle(_ session: ImportSession) {
        places = places.mapValues { place in
            var place = place
            place.target = session.linkTarget(of: place.path)
            return place
        }
    }

    /// The file an address leads to from `folder`, a note named without its extension too.
    func place(at address: String, from folder: [String]) -> Place? {
        ExportPaths.resolved(address, from: folder).flatMap { place(atKey: ExportPaths.key($0)) }
    }

    /// The file an address written from the top of the export, or from a folder around it, leads to.
    func placeFromTop(_ address: String) -> Place? {
        guard let path = ExportPaths.resolved(address, from: []) else { return nil }
        let key = ExportPaths.key(path)
        if let place = place(atKey: key) { return place }
        for start in wrapper.indices {
            let prefix = ExportPaths.key(wrapper[start...]) + "/"
            if key.hasPrefix(prefix), let place = place(atKey: String(key.dropFirst(prefix.count))) { return place }
        }
        return nil
    }

    private func place(atKey key: String) -> Place? {
        for name in [key, key + ".md", key + ".markdown"] {
            if let place = places[name] { return place }
        }
        return nil
    }

    /// The files a wiki link's target may mean: those at its path, else those of its name.
    func places(ofWikiTarget target: String, from folder: [String]) -> [Place] {
        if target.contains("/") {
            if let place = placeFromTop(target) ?? place(at: target, from: folder) { return [place] }
            let suffix = "/" + target.lowercased()
            return (byName[target.split(separator: "/").last.map { $0.lowercased() } ?? ""] ?? [])
                .filter { $0.hasSuffix(suffix) || $0.hasSuffix(suffix + ".md") }.compactMap { places[$0] }
        }
        return (byName[target.lowercased()] ?? []).compactMap { places[$0] }
    }
}

/// Markdown whose links are kept as they are, except those that the import's names or folder would break.
private struct PlainMarkdown: MarkdownDialect {
    let map: PlainFileMap
    let folder: [String]
    let path: VaultPath
    private(set) var findings = ReaderFindings()

    init(map: PlainFileMap, folder: [String], path: VaultPath) {
        self.map = map
        self.folder = folder
        self.path = path
    }

    mutating func link(_ link: MarkdownLinkFound, in line: MarkdownLine) -> (text: String, end: Int)? {
        let destination = link.destination
        guard !destination.isEmpty, !destination.hasPrefix("#"), case .none = WebReference.outside(destination) else { return nil }
        guard let place = map.place(at: destination, from: folder) ?? map.placeFromTop(destination) else {
            findings.add(.simplified, "a link to a file the folder does not hold was kept as written (\(destination.prefix(100)))")
            return nil
        }
        // Written from the note's own folder, neither the note's folders nor the file's path renamed: it leads there still.
        if !destination.hasPrefix("/"), map.place(at: destination, from: folder) != nil, isUnchanged(place), keepsFolder { return nil }
        let heading = ExportPaths.fragment(of: destination).map { "#" + $0 } ?? ""
        return (MarkdownRewriter.wikiLink(place.target + heading, label: line.text(link.labelRange), isEmbed: link.isPicture), link.end)
    }

    private func isUnchanged(_ place: PlainFileMap.Place) -> Bool {
        Array(place.path.components.suffix(place.original.count)) == place.original
    }

    private var keepsFolder: Bool {
        Array(path.components.dropLast().suffix(folder.count)) == folder
    }

    mutating func wikiLink(_ inside: String, isEmbed: Bool, end: Int, in line: MarkdownLine) -> (text: String, end: Int)? {
        let parts = inside.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let whole = parts.first else { return nil }
        let targetEnd = whole.firstIndex(of: "#") ?? whole.endIndex
        let target = whole[..<targetEnd].trimmingSpaces()
        let found = target.isEmpty ? [] : map.places(ofWikiTarget: target, from: folder)
        // A link by name keeps working while a file of that name is there; one by its path while the file is at it.
        guard let place = found.first, !found.contains(where: { target.contains("/") ? leads(target, to: $0.path) : isNamed(target, $0.path) }) else { return nil }
        // In a table the bar before the label is escaped, which the name before it ends with.
        let label = parts.count == 2 ? parts[1] : whole
        return (MarkdownRewriter.wikiLink(place.target + whole[targetEnd...], label: label, isEmbed: isEmbed), end)
    }

    private func leads(_ target: String, to path: VaultPath) -> Bool {
        let written = path.description.lowercased()
        return written == target.lowercased() || written == target.lowercased() + ".md"
    }

    private func isNamed(_ target: String, _ path: VaultPath) -> Bool {
        let name = path.name.lowercased()
        return name == target.lowercased() || name == target.lowercased() + ".md"
    }

    mutating func syntax(at position: Int, in line: MarkdownLine) -> (text: String, end: Int)? {
        nil
    }
}

/// Where the links and pictures of a web page lead.
private struct PlainPageResolver: HTMLReferenceResolving {
    let map: PlainFileMap
    let folder: [String]
    /// The files written from the page itself, by their `data:` address.
    var heldFiles: [String: String] = [:]

    init(map: PlainFileMap, folder: [String]) {
        self.map = map
        self.folder = folder
    }

    func link(to address: String, label: String) -> ResolvedReference {
        reference(address)
    }

    func media(at address: String) -> ResolvedReference {
        if let held = heldFiles[address] { return .vault(target: held, name: nil) }
        return reference(address)
    }

    private func reference(_ address: String) -> ResolvedReference {
        if let place = map.place(at: address, from: folder) { return .vault(target: place.target, name: nil) }
        if case .address(let outside) = WebReference.outside(address) { return .address(outside) }
        // A script, a `data:` address or a file elsewhere on a computer.
        if address.contains(":") { return .none }
        return .missing(String(address.split(separator: "/").last ?? Substring(address)))
    }
}
