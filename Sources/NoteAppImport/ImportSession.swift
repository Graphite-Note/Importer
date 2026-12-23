/**
 * File: ImportSession.swift
 * -------------------------
 * Layer: Note apps
 * Description: What the imports of every note app share: the options and the result of an import, the names claimed in
 *              the vault, the writes with their report, attachments copied in pieces, property types and links by the
 *              shortest name that is one file's alone.
 *
 * Authors: Bahey Shalash
 * Version: 0.4
 * Date: 23/12/2026
 */

import ImporterCore

/// How an import from a note app runs.
public struct AppImportOptions: Sendable {
    /// The vault folder the import writes in, made when missing. The vault's own folder when empty.
    public var destinationFolder: VaultPath
    /// The export's name, for the report.
    public var exportName: String
    /// The day of the import as the report states it (`2026-12-22`), given by the host so that the report reads the
    /// same in tests.
    public var importDate: String
    /// The name of the report note, without extension: the app's name and "import report" when `nil`.
    public var reportName: String?
    /// The seconds the person's time zone is ahead of UTC at a moment, for exports that count their times in UTC.
    /// Without it the times are written in UTC, which the report says.
    public var secondsAheadOfUTC: (@Sendable (_ secondsSince1970: Int64) -> Int)?
    /// Whether notes the app kept in its trash are imported too, into a folder of their own.
    public var importsTrashedNotes: Bool
    /// Called after each note with the notes done and the notes in all (0 while an export does not say how many).
    public var progress: (@Sendable (_ done: Int, _ total: Int) -> Void)?

    public init(destinationFolder: VaultPath, exportName: String, importDate: String, reportName: String? = nil,
                importsTrashedNotes: Bool = false, secondsAheadOfUTC: (@Sendable (Int64) -> Int)? = nil,
                progress: (@Sendable (Int, Int) -> Void)? = nil) {
        self.destinationFolder = destinationFolder
        self.exportName = exportName
        self.importDate = importDate
        self.reportName = reportName
        self.importsTrashedNotes = importsTrashedNotes
        self.secondsAheadOfUTC = secondsAheadOfUTC
        self.progress = progress
    }
}

/// What an import from a note app did.
public struct AppImportResult: Sendable {
    /// The report, as written in the vault.
    public var report: ImportReport
    /// Where the report note is.
    public var reportPath: VaultPath
    /// The type given to each property of the imported notes.
    public var propertyTypes: [String: PropertyType]
    /// Whether the import stopped early because its task was cancelled.
    public var wasCancelled: Bool
}

/// Why an export cannot be imported at all.
public enum AppImportError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The export holds nothing of the format: its name, and the file to choose instead.
    case nothingToImport(format: String, hint: String)
    /// The export's format is not read, and what to do instead.
    case unsupported(String)
    /// No format was recognised in the export.
    case notRecognised

    public var description: String {
        switch self {
        case .nothingToImport(let format, let hint): return "This export holds no note of \(format). \(hint)"
        case .unsupported(let reason): return reason
        case .notRecognised:
            return "No note app's export was recognised in this file. The exports read are Notion (HTML), Evernote (.enex), Bear "
                + "(.bear2bk) and TextBundle, Google Keep (Google Takeout), Roam Research (JSON), Logseq, Apple Journal, Tomboy, "
                + "Apple Notes (the Mac's folder group.com.apple.notes), Microsoft OneNote (.one), and folders of Markdown, HTML or CSV files."
        }
    }
}

/// One thing a reader found while converting a note, for the report.
struct ReaderFinding: Equatable, Sendable {
    var severity: ImportReport.Severity
    var message: String
}

/// The findings of one note, each said once, with how many times it happened.
struct ReaderFindings: Sendable {
    private(set) var counted: [(finding: ReaderFinding, count: Int)] = []
    /// What is left out of many notes alike and is said once for the whole import.
    private(set) var saidOnce: Set<String> = []
    /// The most different findings kept of one note.
    private static let maximumCount = 200

    mutating func add(_ severity: ImportReport.Severity, _ message: String) {
        let finding = ReaderFinding(severity: severity, message: message)
        if let index = counted.firstIndex(where: { $0.finding == finding }) {
            counted[index].count += 1
        } else if counted.count >= ReaderFindings.maximumCount {
            // Only a damaged or crafted note has so many different ones, and each is compared with all before it.
            let rest = ReaderFinding(severity: .simplified, message: "more was found in this note than the report lists")
            if counted.last?.finding == rest { counted[counted.count - 1].count += 1 } else { counted.append((rest, 1)) }
        } else {
            counted.append((finding, 1))
        }
    }

    /// Notes that something was left out, said once for the whole import: the messages must be few.
    mutating func addOnce(_ message: String) {
        saidOnce.insert(message)
    }

    mutating func add(_ other: ReaderFindings) {
        saidOnce.formUnion(other.saidOnce)
        for (finding, count) in other.counted {
            for _ in 0..<count { add(finding.severity, finding.message) }
        }
    }

    var isEmpty: Bool {
        counted.isEmpty && saidOnce.isEmpty
    }
}

/// An import under way: the vault it writes to, the names it has taken there, and its report.
///
/// An importer first claims a place for every note and attachment, then converts and writes, so that every link is
/// written knowing where its target is and whether another file has the same name.
struct ImportSession {
    let destination: any ImportDestination
    let options: AppImportOptions
    let root: VaultPath
    /// The folder attachments go in, `Attachments` in the import's folder.
    let attachmentsFolder: VaultPath
    private(set) var report: ImportReport
    private(set) var propertyTypes: [String: PropertyType] = [:]
    var wasCancelled = false
    private var reportPath: VaultPath
    private var folderNames: [VaultPath: VaultFolderNames] = [:]
    private var createdFolders: Set<VaultPath> = []
    /// How many files of the import have each link name.
    private var linkNameCounts: [String: Int] = [:]
    private var reportedTypeConflicts: Set<String> = []
    private var changedTags: [String: String] = [:]
    private var onceMessages: Set<String> = []
    private var writesUTC = false

    /// An import of `format`'s export into `destination`.
    init(format: String, tree: ExportFileTree, destination: any ImportDestination, options: AppImportOptions) async throws {
        self.destination = destination
        self.options = options
        root = options.destinationFolder
        attachmentsFolder = root.appending("Attachments") ?? root
        report = ImportReport(title: "\(format) import", source: "Imported from \(options.exportName) on \(options.importDate).")
        reportPath = root
        for skipped in tree.skippedEntries {
            report.record(.leftOut, at: nil, "\(skipped.origin) was not read: \(skipped.reason).")
        }
        var names = VaultFolderNames(existingNames: try await destination.names(inFolderAt: root))
        let stem = names.claimStem(VaultFileName.stem(forTitle: options.reportName ?? "\(format) import report"), withEachOf: ["md"])
        folderNames[root] = names
        reportPath = root.appending("\(stem).md") ?? root
    }

    // MARK: Places

    private mutating func names(in folder: VaultPath) async throws -> VaultFolderNames {
        if let known = folderNames[folder] { return known }
        return VaultFolderNames(existingNames: try await destination.names(inFolderAt: folder))
    }

    /// Takes a note's name for `title` in `folder`.
    mutating func claimNote(titled title: String, in folder: VaultPath) async throws -> VaultPath {
        try await claimFile(stem: VaultFileName.stem(forTitle: title), pathExtension: "md", in: folder)
    }

    /// Takes a note's name for `title` in `folder`, and the folder of that name for the pages below it.
    mutating func claimNoteWithFolder(titled title: String, in folder: VaultPath) async throws -> (note: VaultPath, folder: VaultPath) {
        if folderNames[folder] == nil { folderNames[folder] = try await names(in: folder) }
        let stem = folderNames[folder, default: VaultFolderNames()].claimStem(VaultFileName.stem(forTitle: title), withEachOf: ["md", nil])
        let path = folder.appending("\(stem).md") ?? folder
        linkNameCounts[ImportSession.linkName(of: path).lowercased(), default: 0] += 1
        return (path, folder.appending(stem) ?? folder)
    }

    /// Takes a name for the file `name` in `folder`, cleaned as every vault name is.
    mutating func claimAttachment(named name: String, in folder: VaultPath? = nil) async throws -> VaultPath {
        let (stem, pathExtension) = ImportSession.cleanedFileName(name)
        return try await claimFile(stem: stem, pathExtension: pathExtension, in: folder ?? attachmentsFolder)
    }

    /// Takes a name for a base called `name` in `folder`.
    mutating func claimBase(named name: String, in folder: VaultPath) async throws -> VaultPath {
        try await claimFile(stem: VaultFileName.stem(forTitle: name), pathExtension: "base", in: folder)
    }

    private mutating func claimFile(stem: String, pathExtension: String?, in folder: VaultPath) async throws -> VaultPath {
        if folderNames[folder] == nil { folderNames[folder] = try await names(in: folder) }
        // Claimed in place: a copy of the names a note would make a folder of many thousands slow.
        let claimed = folderNames[folder, default: VaultFolderNames()].claim(stem: stem, pathExtension: pathExtension)
        let path = folder.appending(claimed) ?? folder
        linkNameCounts[ImportSession.linkName(of: path).lowercased(), default: 0] += 1
        return path
    }

    /// The folder `name` in `folder`, its name made safe, shared with an earlier claim of the same name.
    func folder(named name: String, in folder: VaultPath) -> VaultPath {
        folder.appending(VaultFileName.stem(forTitle: name)) ?? folder
    }

    /// Takes a folder of its own for `name` in `folder`: `name 2` when there is one already.
    mutating func claimFolder(named name: String, in folder: VaultPath) async throws -> VaultPath {
        var names = try await names(in: folder)
        let claimed = names.claim(stem: VaultFileName.stem(forTitle: name))
        folderNames[folder] = names
        return folder.appending(claimed) ?? folder
    }

    /// A file's name split at its extension, its stem cleaned as every vault name is.
    static func cleanedFileName(_ name: String) -> (stem: String, pathExtension: String?) {
        if let dot = name.lastIndex(of: "."), dot != name.startIndex {
            let candidate = name[name.index(after: dot)...]
            if !candidate.isEmpty, candidate.count <= 10, candidate.allSatisfy({ $0.isLetter || $0.isNumber }) {
                return (VaultFileName.stem(forTitle: String(name[..<dot])), String(candidate))
            }
        }
        return (VaultFileName.stem(forTitle: name), nil)
    }

    // MARK: Links

    private static func linkName(of path: VaultPath) -> String {
        path.name.hasSuffix(".md") ? String(path.name.dropLast(3)) : path.name
    }

    /// What a link to `path` names: the file's name alone when no other file of the import has it, else its vault path.
    /// A note is named without its extension.
    func linkTarget(of path: VaultPath) -> String {
        let name = ImportSession.linkName(of: path)
        guard linkNameCounts[name.lowercased(), default: 0] > 1 else { return name }
        return ((path.parent?.components ?? []) + [name]).joined(separator: "/")
    }

    /// A wiki link to `path`, showing `label` where that is not the target itself.
    func wikiLink(to path: VaultPath, heading: String? = nil, label: String? = nil, isEmbed: Bool = false) -> MarkdownInline {
        let target = linkTarget(of: path)
        let whole = heading.map { target + "#" + $0 } ?? target
        let shown = label.flatMap { $0.isEmpty || $0 == whole ? nil : $0 } ?? (whole.contains("/") && !isEmbed ? ImportSession.linkName(of: path) : nil)
        return .wikiLink(target: whole, label: shown, isEmbed: isEmbed)
    }

    // MARK: Report

    mutating func record(_ severity: ImportReport.Severity, at path: VaultPath?, _ message: String) {
        report.record(severity, at: path, message)
    }

    /// Records a finding of the whole import once, however many notes it holds for.
    mutating func recordOnce(_ severity: ImportReport.Severity, _ message: String) {
        if onceMessages.insert(message).inserted { report.record(severity, at: nil, message) }
    }

    mutating func record(_ findings: ReaderFindings, at path: VaultPath?) {
        for message in findings.saidOnce.sorted() { recordOnce(.simplified, message) }
        for (finding, count) in findings.counted {
            report.record(finding.severity, at: path, count == 1 ? finding.message : "\(finding.message) (\(count) times)")
        }
    }

    // MARK: Properties

    /// Gives the property `name` its type, the first one given kept for the whole import.
    mutating func assign(_ name: String, _ type: PropertyType, at path: VaultPath) {
        guard let existing = propertyTypes[name] else {
            propertyTypes[name] = type
            return
        }
        if existing == .date, type == .datetime {
            propertyTypes[name] = .datetime
        } else if existing != type, !(existing == .datetime && type == .date), reportedTypeConflicts.insert(name).inserted {
            report.record(.simplified, at: path, "the property “\(name)” is \(type.rawValue) here but \(existing.rawValue) in an "
                + "earlier note, and a vault gives a property one type: it is typed \(existing.rawValue)")
        }
    }

    /// Gives every property of `frontMatter` the type of its value.
    mutating func assignTypes(of frontMatter: FrontMatter, at path: VaultPath) {
        for (name, value) in frontMatter.properties {
            let type: PropertyType
            switch value {
            case .text: type = .text
            case .number: type = .number
            case .checkbox: type = .checkbox
            case .date(let text): type = text.contains("T") ? .datetime : .date
            case .list: type = name == "tags" ? .tags : .multitext
            }
            if name == "aliases" || name == "cssclasses" { continue }
            assign(name, type, at: path)
        }
    }

    /// The property value of the moment `seconds` after the start of 1970, in the person's time zone when the host
    /// gave it. `nil` for a moment no calendar has.
    mutating func dateTime(secondsSince1970 seconds: Int64) -> PropertyValue? {
        guard abs(seconds) < 1 << 40 else { return nil }
        let ahead = options.secondsAheadOfUTC?(seconds) ?? 0
        guard let dateTime = CivilDateTime(secondsSince1970: seconds + Int64(ahead)) else { return nil }
        if options.secondsAheadOfUTC == nil { writesUTC = true }
        return .date(dateTime.dateTimeText)
    }

    /// The property value of an ISO 8601 text: a moment in the person's time zone, a time without a time zone as it is.
    mutating func dateTime(iso8601 text: String) -> PropertyValue? {
        guard let reading = CivilDateTime.reading(iso8601: text) else { return nil }
        guard reading.hasTime else { return .date(reading.dateTime.dateText) }
        guard reading.secondsAheadOfUTC != nil else { return .date(reading.dateTime.dateTimeText) }
        return dateTime(secondsSince1970: reading.secondsSince1970)
    }

    /// `names` as Obsidian's tags, each once, those written another way kept for the report.
    mutating func tags(_ names: [String]) -> [String] {
        var tags: [String] = []
        for name in names {
            guard let tag = TagName.cleaned(name) else { continue }
            let written = name.trimmingSpacesAndLineBreaks()
            if tag != written.trimming(anyOf: "#") { changedTags[written] = tag }
            if !tags.contains(where: { $0.lowercased() == tag.lowercased() }) { tags.append(tag) }
        }
        return tags
    }

    /// `title` on one line where the note at `path` is not named by it, `nil` where it is.
    static func titleKept(_ title: String, besideNoteAt path: VaultPath) -> String? {
        let whole = title.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return whole.isEmpty || whole == linkName(of: path) ? nil : whole
    }

    /// The properties that keep a title its note's name could not hold: `title`, and an alias links can name.
    static func keepTitle(_ title: String, of path: VaultPath, in frontMatter: inout FrontMatter) {
        guard let whole = titleKept(title, besideNoteAt: path) else { return }
        frontMatter.set("title", to: .text(whole))
        if case .list(let aliases)? = frontMatter["aliases"] {
            if !aliases.contains(whole) { frontMatter.set("aliases", to: .list([whole] + aliases)) }
        } else {
            frontMatter.set("aliases", to: .list([whole]))
        }
    }

    // MARK: Writes

    private mutating func createFolder(of path: VaultPath) async throws {
        guard let folder = path.parent, createdFolders.insert(folder).inserted else { return }
        try await destination.createFolder(at: folder)
    }

    /// Writes a note of `frontMatter` and `body` at `path`, a place claimed for it. `keptLines` are the properties the note
    /// had already, which stay as written, those of `frontMatter` they lack after them.
    mutating func writeNote(_ frontMatter: FrontMatter, keeping keptLines: [String]? = nil, body: String, at path: VaultPath) async throws {
        try await createFolder(of: path)
        let added = keptLines.map { NoteHeader.leavingOut($0, from: frontMatter) } ?? frontMatter
        assignTypes(of: added, at: path)
        var text = body
        while text.hasPrefix("\n") { text.removeFirst() }
        if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
        // Text that starts with `---` would be read as the note's properties.
        if added.isEmpty, keptLines == nil, text.hasPrefix("---\n") { text = "***\n" + text.dropFirst(4) }
        let header = keptLines.map { NoteHeader.merged($0, with: added) } ?? added.yaml
        try await destination.writeNewFile(Array((header + text).utf8), at: path)
        report.recordWritten(.note, at: path)
    }

    mutating func writeBase(_ base: BaseFile, at path: VaultPath) async throws {
        try await createFolder(of: path)
        try await destination.writeNewFile(Array(base.yaml.utf8), at: path)
        report.recordWritten(.base, at: path)
    }

    mutating func writeAttachment(_ bytes: [UInt8], at path: VaultPath) async throws {
        try await createFolder(of: path)
        try await destination.writeNewFile(bytes, at: path)
        report.recordWritten(.attachment, at: path)
    }

    /// A new attachment at `path`, written piece by piece. `finishAttachment` records it.
    mutating func startAttachment(at path: VaultPath) async throws -> any ImportFileWriting {
        try await createFolder(of: path)
        return try await destination.createNewFile(at: path)
    }

    mutating func finishAttachment(_ writer: any ImportFileWriting, at path: VaultPath) async throws {
        try await writer.close()
        report.recordWritten(.attachment, at: path)
    }

    /// Copies `file` to `path` piece by piece, a failure recorded.
    mutating func copy(_ file: ExportFile, to path: VaultPath) async {
        var writer: (any ImportFileWriting)?
        do {
            var reader = try await file.openReader()
            let started = try await startAttachment(at: path)
            writer = started
            while let piece = try await reader.read() { try await started.append(piece) }
            writer = nil
            try await finishAttachment(started, at: path)
        } catch {
            do {
                try await writer?.close()
            } catch {
                // The copy has failed already, which is recorded below.
            }
            record(.failed, at: path, "\(file.origin) could not be copied whole: \(ImportReport.text(describing: error)).")
        }
    }

    // MARK: End

    /// Whether the import's task was cancelled, noted for the report.
    mutating func isCancelled() -> Bool {
        if Task.isCancelled { wasCancelled = true }
        return wasCancelled
    }

    /// Writes the property types and the report, and gives the import's result.
    mutating func finish() async throws -> AppImportResult {
        if !changedTags.isEmpty {
            let shown = changedTags.sorted { $0.key < $1.key }
            let listed = shown.prefix(20).map { "“\($0.key)” as #\($0.value)" }.joined(separator: ", ")
            record(.simplified, at: nil, "tags hold letters, digits, “-”, “_” and “/”, so some were written another way: \(listed)"
                + (shown.count > 20 ? " and \(shown.count - 20) more" : ""))
        }
        if writesUTC {
            record(.simplified, at: nil, "times are written in UTC, the time zone the export counts them in")
        }
        if !propertyTypes.isEmpty {
            do {
                for name in try await destination.assignPropertyTypes(propertyTypes) {
                    record(.simplified, at: nil, "the property “\(name)” already has another type in this vault, which it keeps")
                }
            } catch {
                record(.failed, at: nil, "the property types could not be written: \(ImportReport.text(describing: error)).")
            }
        }
        if wasCancelled {
            record(.leftOut, at: nil, "the import was stopped before its end: the notes and attachments not listed here were not imported.")
        }
        try await createFolder(of: reportPath)
        try await destination.writeNewFile(Array(report.markdown.utf8), at: reportPath)
        return AppImportResult(report: report, reportPath: reportPath, propertyTypes: propertyTypes, wasCancelled: wasCancelled)
    }
}

/// `count` things in words: `1 file`, `2 files`.
func counted(_ count: Int, _ thing: String) -> String {
    "\(count) \(thing)" + (count == 1 ? "" : "s")
}

/// Names written as Obsidian's tags.
enum TagName {
    /// `name` as a tag, without its `#`: letters, digits, `-`, `_` and `/` kept, anything else a hyphen. A tag of digits
    /// alone, which is none in Obsidian, gets `_` before it. `nil` when nothing is left.
    static func cleaned(_ name: String) -> String? {
        var tag = ""
        for character in name.trimming(where: { $0.isSpaceOrLineBreak || $0 == "#" }) {
            if isAllowed(character) {
                tag.append(character)
            } else if !tag.isEmpty, tag.last != "-", tag.last != "/" {
                tag.append("-")
            }
        }
        let parts = tag.split(separator: "/", omittingEmptySubsequences: true).map { $0.trimmingCharacters(of: "-") }.filter { !$0.isEmpty }
        let joined = parts.joined(separator: "/")
        guard !joined.isEmpty else { return nil }
        return joined.allSatisfy({ $0.isNumber }) ? "_" + joined : joined
    }

    /// Whether a tag may hold `character`: a letter, a digit, `-`, `_`, `/`, or an emoji or other sign beyond ASCII that is
    /// no space and no punctuation.
    static func isAllowed(_ character: Character) -> Bool {
        if character.isLetter || character.isNumber || character == "-" || character == "_" || character == "/" { return true }
        return !character.isASCII && !character.isWhitespace && !character.isPunctuation
    }
}

extension Substring {
    fileprivate func trimmingCharacters(of characters: String) -> String {
        trimming(anyOf: characters)
    }
}
