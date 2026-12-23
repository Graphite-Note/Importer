/**
 * File: EvernoteImporter.swift
 * ----------------------------
 * Layer: Note apps
 * Description: Imports Evernote's export files into a vault: a folder a notebook, each note with its tags and dates, its
 *              ENML as Markdown, its tasks as check boxes, and its pictures and files decoded in pieces beside the notes
 *              and matched to their places by MD5.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import ImporterCore

/// Imports Evernote's `.enex` files, one a notebook.
///
/// Each file is read twice. The first pass keeps each note's title and the checksum, type and name of its files, and
/// claims a place for them all, so that the second pass writes every link and picture as it converts a note.
public enum EvernoteImporter {
    /// Imports the notebooks whose files are in `tree` into `destination`.
    public static func importExport(_ tree: ExportFileTree, into destination: any ImportDestination,
                                    options: AppImportOptions) async throws -> AppImportResult {
        let files = tree.files.filter { $0.name.lowercased().hasSuffix(".enex") }
        guard !files.isEmpty else {
            throw AppImportError.nothingToImport(format: "Evernote", hint: "In Evernote, export a notebook as an .enex file and choose that file.")
        }
        var session = try await ImportSession(format: "Evernote", tree: tree, destination: destination, options: options)
        var notebooks: [Notebook] = []
        for file in files where !session.isCancelled() { notebooks.append(try await plan(file, session: &session)) }
        for file in tree.files where !file.name.lowercased().hasSuffix(".enex") {
            session.record(.leftOut, at: nil, "\(file.origin) is no .enex file and was not imported.")
        }

        // The link target of each note, by its title in lowercase; the first of several with one title.
        var targets: [String: String] = [:]
        for note in notebooks.flatMap({ notebook in notebook.notes }) where targets[note.title.lowercased()] == nil {
            targets[note.title.lowercased()] = session.linkTarget(of: note.path)
        }
        let total = notebooks.reduce(0) { $0 + $1.notes.count }
        var done = 0
        for notebook in notebooks {
            try await write(notebook, targets: targets, session: &session, done: &done, total: total)
        }
        return try await session.finish()
    }

    /// What the first pass keeps of a notebook.
    private struct Notebook {
        var file: ExportFile
        var notes: [PlannedNote] = []
    }

    private struct PlannedNote {
        var title: String
        var path: VaultPath
        var resources: [PlannedResource]
    }

    private struct PlannedResource {
        var hash: String
        var name: String
        /// Where the file is written, `nil` for one that is damaged or that the note holds already.
        var path: VaultPath?
    }

    private static func plan(_ file: ExportFile, session: inout ImportSession) async throws -> Notebook {
        var notebook = Notebook(file: file)
        let stem = String(file.name.dropLast(5))
        let folder = session.folder(named: stem, in: session.root)
        var found: [(resource: EvernoteResource, hash: String, isEmpty: Bool)] = []
        var checksum = MD5()
        var isEmpty = true
        do {
            var reader = EvernoteExportReader(try await file.openReader())
            while let item = try await reader.next() {
                switch item {
                case .resourceData(let bytes):
                    checksum.update(with: bytes)
                    isEmpty = false
                case .resourceEnd(let resource):
                    found.append((resource, checksum.hexadecimal, isEmpty))
                    checksum = MD5()
                    isEmpty = true
                case .note(let note):
                    let title = note.title.isEmpty ? VaultFileName.untitledStem : note.title
                    let path = try await session.claimNote(titled: title, in: folder)
                    var resources: [PlannedResource] = []
                    for (index, (resource, hash, isEmpty)) in found.enumerated() {
                        let name = resource.fileName.isEmpty ? "\(title)\(found.count > 1 ? " \(index + 1)" : "").\(MediaType.pathExtension(of: resource.mediaType))"
                            : resource.fileName
                        var planned = PlannedResource(hash: hash, name: name, path: nil)
                        if isEmpty || !resource.isComplete {
                            session.record(.leftOut, at: path, "the file “\(name)” is \(isEmpty ? "empty" : "damaged") in the export and was not written")
                        } else if !resources.contains(where: { $0.hash == hash && $0.path != nil }) {
                            planned.path = try await session.claimAttachment(named: name, in: folder.appending("Attachments") ?? folder)
                        }
                        resources.append(planned)
                    }
                    notebook.notes.append(PlannedNote(title: title, path: path, resources: resources))
                    found = []
                    checksum = MD5()
                    isEmpty = true
                }
                if session.isCancelled() { break }
            }
            if !reader.isEvernoteExport { session.record(.failed, at: nil, "\(file.origin) is no Evernote export: it holds no `en-export` element.") }
        } catch let error as ImportDestinationError {
            throw error
        } catch {
            session.record(.failed, at: nil, "\(file.origin) could not be read whole: \(ImportReport.text(describing: error)). "
                + "Imported from before that place: \(counted(notebook.notes.count, "note")).")
        }
        return notebook
    }

    private static func write(_ notebook: Notebook, targets: [String: String], session: inout ImportSession, done: inout Int,
                              total: Int) async throws {
        var noteIndex = 0
        var resourceIndex = 0
        var writer: (any ImportFileWriting)?
        var hasFailed = false
        do {
            var reader = EvernoteExportReader(try await notebook.file.openReader())
            while noteIndex < notebook.notes.count, let item = try await reader.next() {
                let planned = notebook.notes[noteIndex]
                let resource = resourceIndex < planned.resources.count ? planned.resources[resourceIndex] : nil
                switch item {
                case .resourceData(let bytes):
                    guard let path = resource?.path, !hasFailed else { continue }
                    do {
                        if writer == nil { writer = try await session.startAttachment(at: path) }
                        try await writer?.append(bytes)
                    } catch {
                        hasFailed = true
                        session.record(.failed, at: path, "the file could not be written: \(ImportReport.text(describing: error)).")
                    }
                case .resourceEnd:
                    if let finished = writer, let path = resource?.path, !hasFailed { try await session.finishAttachment(finished, at: path) }
                    writer = nil
                    hasFailed = false
                    resourceIndex += 1
                case .note(let note):
                    try await write(note, planned: planned, targets: targets, session: &session)
                    noteIndex += 1
                    resourceIndex = 0
                    writer = nil
                    hasFailed = false
                    done += 1
                    session.options.progress?(done, total)
                }
                if session.isCancelled() { return }
            }
        } catch {
            // The first pass has reported a file that cannot be read whole; a write that fails is said here.
            session.record(.failed, at: noteIndex < notebook.notes.count ? notebook.notes[noteIndex].path : nil,
                           "the import of \(notebook.file.origin) stopped here: \(ImportReport.text(describing: error)).")
        }
    }

    private static func write(_ note: EvernoteNote, planned: PlannedNote, targets: [String: String],
                              session: inout ImportSession) async throws {
        var findings = ReaderFindings()
        var frontMatter = FrontMatter()
        ImportSession.keepTitle(planned.title, of: planned.path, in: &frontMatter)
        let tags = session.tags(note.tags)
        if !tags.isEmpty { frontMatter.set("tags", to: .list(tags)) }
        if let created = session.dateTime(iso8601: note.created) { frontMatter.set("created", to: created) }
        if let updated = session.dateTime(iso8601: note.updated) { frontMatter.set("updated", to: updated) }
        readAttributes(of: note, into: &frontMatter, session: &session)

        var blocks: [MarkdownBlock] = []
        if !note.contentEncoding.isEmpty {
            findings.add(.leftOut, "the note's text is encrypted in the export (\(note.contentEncoding)) and was left out")
        } else {
            var resolver = EvernoteResolver(notes: targets)
            for resource in planned.resources {
                if let path = resource.path { resolver.files[resource.hash] = session.linkTarget(of: path) }
            }
            for task in note.tasks.sorted(by: { $0.sortWeight < $1.sortWeight }) {
                resolver.tasks[task.group, default: []].append(item(of: task, session: &session))
            }
            let shownGroups = resolver.tasks.keys.filter { !$0.isEmpty && note.content.contains(text: $0) }
            let document = HTMLDocument(note.content, maximumDepth: HTMLContentReader<EvernoteResolver>.maximumDepth)
            let root = document.firstElement(where: { $0.tagName == "en-note" }) ?? document.root
            var reader = HTMLContentReader(resolver: resolver)
            blocks = reader.blocks(of: root)
            findings.add(reader.findings)
            // Tasks whose group the text does not name go at the note's end, as Evernote's exports leave some groups out.
            let unplaced = resolver.tasks.filter { !shownGroups.contains($0.key) }.sorted { $0.key < $1.key }.flatMap { $0.value }
            if !unplaced.isEmpty { blocks.append(.bulletList(unplaced)) }
            let content = note.content.lowercased()
            let unshown = planned.resources.filter { $0.path != nil && !content.contains(text: $0.hash) }
            for resource in unshown {
                if let path = resource.path { blocks.append(.paragraph([session.wikiLink(to: path, isEmbed: true)])) }
            }
            if !unshown.isEmpty { findings.add(.simplified, "files the note holds without showing them in its text were added at its end") }
        }
        if let finding = note.encodingFinding { findings.add(.simplified, finding) }
        if note.isContentCut { findings.add(.leftOut, "the end of the note was left out: its text is longer than 64 MB") }
        if note.isCutShort { findings.add(.failed, "the export ends inside this note: what it still holds of it was imported") }
        let body = MarkdownWriter.markdown(for: blocks)
        if body.contains(text: "evernote:///") {
            findings.add(.simplified, "links to notes this import does not hold still open Evernote")
        }
        do {
            try await session.writeNote(frontMatter, body: body, at: planned.path)
        } catch {
            findings.add(.failed, "the note could not be written: \(ImportReport.text(describing: error))")
        }
        session.record(findings, at: planned.path)
    }

    private static func readAttributes(of note: EvernoteNote, into frontMatter: inout FrontMatter, session: inout ImportSession) {
        var latitude = "", longitude = ""
        for (name, value) in note.attributes {
            switch name {
            case "source-url": frontMatter.set("source", to: .text(value))
            case "author": frontMatter.set("author", to: .text(value))
            case "latitude": latitude = value
            case "longitude": longitude = value
            case "reminder-time": if let date = session.dateTime(iso8601: value) { frontMatter.set("reminder", to: date) }
            case "reminder-done-time": if let date = session.dateTime(iso8601: value) { frontMatter.set("reminder-done", to: date) }
            // How the note came to Evernote, and its place in the reminder list.
            case "source", "source-application", "reminder-order", "altitude", "application-data", "content-class", "subject-date":
                session.recordOnce(.simplified, "Evernote's own notes on a note were left out: the app it came from, its altitude, its place among the reminders")
            default:
                session.recordOnce(.simplified, "the note attribute “\(name)” was left out")
            }
        }
        if !latitude.isEmpty, !longitude.isEmpty { frontMatter.set("location", to: .text("\(latitude), \(longitude)")) }
    }

    /// A task as a check box, with its due date and its flag in the signs the Tasks plugin and Graphite read.
    private static func item(of task: EvernoteTask, session: inout ImportSession) -> MarkdownListItem {
        var text = task.title
        if task.isFlagged { text += " ⏫" }
        if let due = day(task.dueDate, session: &session) { text += " 📅 " + due }
        for reminder in task.reminderDates {
            if case .date(let date)? = session.dateTime(iso8601: reminder) { text += " ⏰ " + date.prefix(16).replacingEvery("T", with: " ") }
        }
        return MarkdownListItem(checkbox: task.isDone, blocks: [.paragraph([.text(text)])])
    }

    private static func day(_ text: String, session: inout ImportSession) -> String? {
        guard case .date(let date)? = session.dateTime(iso8601: text) else { return nil }
        return String(date.prefix(10))
    }
}

/// Where the links and files of an Evernote note lead.
private struct EvernoteResolver: HTMLReferenceResolving {
    /// The link target of each note, by its title in lowercase.
    var notes: [String: String]
    /// The link target of each of the note's files, by its MD5 checksum.
    var files: [String: String] = [:]
    /// The tasks of the note, by their group.
    var tasks: [String: [MarkdownListItem]] = [:]

    func link(to address: String, label: String) -> ResolvedReference {
        let lowered = address.lowercased()
        // A link to a note names it by an identifier the export gives to no note. Its text is the note's title, unless
        // the person changed it.
        if lowered.hasPrefix("evernote:") || (lowered.hasPrefix("https://www.evernote.com/shard/") && lowered.contains(text: "/nl/")) {
            return notes[label.lowercased()].map { .vault(target: $0, name: label) } ?? .address(address)
        }
        return WebReference.outside(address)
    }

    func media(at address: String) -> ResolvedReference {
        WebReference.outside(address)
    }

    func media(withHash hash: String) -> ResolvedReference {
        files[hash].map { .vault(target: $0, name: nil) } ?? .missing("MD5 " + hash)
    }

    func tasks(inGroup identifier: String) -> [MarkdownListItem] {
        tasks[identifier] ?? []
    }
}

/// Addresses outside an export.
enum WebReference {
    /// `address` when it leads somewhere from any computer: a web address, a mail address, another app's link. Scripts,
    /// data and files of the computer a note was made on lead nowhere.
    static func outside(_ address: String) -> ResolvedReference {
        guard let colon = address.firstIndex(of: ":") else { return address.hasPrefix("//") ? .address("https:" + address) : .none }
        let scheme = address[..<colon].lowercased()
        guard !scheme.isEmpty, scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }),
            !["javascript", "vbscript", "data", "file", "blob", "about", "cid"].contains(scheme)
        else { return .none }
        return .address(address)
    }
}
