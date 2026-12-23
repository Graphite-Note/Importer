/**
 * File: AppleNotesImporter.swift
 * ------------------------------
 * Layer: Note apps
 * Description: Imports the library of Apple's Notes on the Mac into a vault, from the folder its database is in: folders,
 *              notes with their styles, lists, tables, tags and links to each other, and their pictures and files.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore

/// Imports the folder of Apple's Notes, `~/Library/Group Containers/group.com.apple.notes`, or a copy of it: its database
/// `NoteStore.sqlite`, with the changes in `NoteStore.sqlite-wal`, and the files in `Accounts`.
///
/// The folder is only read. A note locked with a password is reported by its name: its text is encrypted, and the import
/// asks for no password.
public enum AppleNotesImporter {
    /// The name of Notes' database.
    static let databaseName = "NoteStore.sqlite"

    private static let hint = "In the Finder choose Go, Go to Folder, ~/Library/Group Containers, and choose the folder group.com.apple.notes there, or a copy of it. "
        + "Quit Notes first."

    private struct PlannedNote {
        var note: AppleNotesLibrary.Note
        var title: String
        var path: VaultPath
        /// The attachments that belong to the note, by their places in the library.
        var attachments: [Int]
    }

    /// Where an attachment's file goes.
    private struct PlannedFile {
        var file: ExportFile
        var path: VaultPath
        /// Whether it is only the small preview Notes keeps.
        var isPreview: Bool
    }

    /// What the first pass finds, for the second to write.
    private struct Plan {
        var library: AppleNotesLibrary
        var files: AppleNotesFiles
        var notes: [PlannedNote] = []
        /// The place in the library of each attachment, by its identifier.
        var attachments: [String: Int] = [:]
        /// The file of each attachment that has one.
        var plannedFiles: [Int: PlannedFile] = [:]
        /// The attachments a gallery or a scan holds, in their order.
        var pages: [Int: [Int]] = [:]
        /// The pages of scans that have a document, which are not written beside it.
        var pagesOfDocuments: Set<Int> = []
        var links = AppleNotesLinks()
    }

    /// Imports the notes in `tree` into `destination`. `temporaryStorage` holds the database while it is read when `tree`
    /// is a zip, a file of which cannot be read by range.
    public static func importExport(_ tree: ExportFileTree, into destination: any ImportDestination, options: AppImportOptions,
                                    temporaryStorage: any TemporaryStorage) async throws -> AppImportResult {
        // The library is the one nearest the top, should a copy of another be inside it.
        let databases = tree.files.filter { $0.name.lowercased() == databaseName.lowercased() }
        guard let database = databases.min(by: { $0.pathComponents.count < $1.pathComponents.count }) else {
            throw AppImportError.nothingToImport(format: "Apple Notes", hint: hint)
        }
        let folder = Array(database.pathComponents.dropLast())
        let logName = databaseName.lowercased() + "-wal"
        let log = tree.files.first { $0.name.lowercased() == logName && Array($0.pathComponents.dropLast()) == folder }

        let source: any RandomAccessSource
        var logSource: (any RandomAccessSource)?
        let file: SQLiteFile
        let fingerprint: SQLiteFile.Fingerprint
        do {
            // The log first: a change Notes writes between the two is then in neither, not in one alone.
            logSource = try await log?.randomAccessSource(temporaryStorage: temporaryStorage)
            source = try await database.randomAccessSource(temporaryStorage: temporaryStorage)
            fingerprint = try await SQLiteFile.fingerprint(of: source, writeAheadLog: logSource)
            file = try await SQLiteFile.open(source, writeAheadLog: logSource)
        } catch {
            throw AppImportError.unsupported("\(database.origin) cannot be read: \(reason(for: error)). \(hint)")
        }
        var session = try await ImportSession(format: "Apple Notes", tree: tree, destination: destination, options: options)
        let library = try await AppleNotesLibrary.read(file)
        for problem in library.problems { session.record(.failed, at: nil, problem) }
        for other in databases where other.path != database.path {
            session.record(.leftOut, at: nil, "\(other.origin) is another library and was not imported: choose its folder to import it.")
        }
        if let reason = file.unreadLogReason {
            session.record(.failed, at: nil, "the latest changes, kept in \(log?.origin ?? logName), could not be read (\(reason)): the notes are as they were before them.")
        } else if log == nil {
            session.record(.simplified, at: nil, "there is no \(databaseName)-wal beside the database. If Notes was open when it was copied, the latest changes are missing.")
        }

        var plan = Plan(library: library, files: AppleNotesFiles(tree, below: folder))
        try await makePlan(&plan, session: &session)
        for (index, planned) in plan.notes.enumerated() {
            if session.isCancelled() { break }
            await write(planned, plan: plan, session: &session)
            session.options.progress?(index + 1, plan.notes.count)
        }
        try await reportUnread(plan, session: &session)
        if await hasChanged(since: fingerprint, database: database, log: log) {
            session.record(.simplified, at: nil, "Notes changed its library while it was read. A note that is missing or cut short here is whole after an import with Notes quit.")
        }
        return try await session.finish()
    }

    private static func reason(for error: any Error) -> String {
        (error as? SQLiteFileError)?.reason ?? ImportReport.text(describing: error)
    }

    /// Whether the library read where it lies is no longer as it was when the import began.
    private static func hasChanged(since fingerprint: SQLiteFile.Fingerprint, database: ExportFile, log: ExportFile?) async -> Bool {
        guard database.isReadInPlace else { return false }
        do {
            // Opened again, as a source keeps the size its file had. The storage is not used: neither file is in a zip.
            let storage = MemoryTemporaryStorage()
            let logSource = try await log?.randomAccessSource(temporaryStorage: storage)
            return try await SQLiteFile.fingerprint(of: try await database.randomAccessSource(temporaryStorage: storage), writeAheadLog: logSource) != fingerprint
        } catch {
            return true
        }
    }

    // MARK: First pass

    /// Claims a place for every note and file, so that each link is written knowing where it leads.
    private static func makePlan(_ plan: inout Plan, session: inout ImportSession) async throws {
        let library = plan.library
        var attachmentsOfNote: [Int64: [Int]] = [:]
        var indexOfKey: [Int64: Int] = [:]
        for (index, attachment) in library.attachments.enumerated() {
            if !attachment.identifier.isEmpty { plan.attachments[attachment.identifier] = index }
            indexOfKey[attachment.key] = index
        }
        for (index, attachment) in library.attachments.enumerated() {
            let parent = attachment.parent.flatMap { indexOfKey[$0] }
            if let parent { plan.pages[parent, default: []].append(index) }
            if let note = attachment.note ?? parent.flatMap({ library.attachments[$0].note }) { attachmentsOfNote[note, default: []].append(index) }
        }

        let deleted = Set(library.notes.filter { $0.isMarkedForDeletion || isInRecentlyDeleted($0.folder, of: library) }.map { $0.key })
        if !deleted.isEmpty, !session.options.importsTrashedNotes {
            session.record(.leftOut, at: nil, "not imported: \(counted(deleted.count, "note")) in Recently Deleted.")
        }
        if library.emptyNoteCount > 0 {
            session.record(.leftOut, at: nil, "not imported: \(counted(library.emptyNoteCount, "record")) without title, text or folder, which Notes keeps of notes deleted for good.")
        }
        let smartFolders = library.folders.values.filter { $0.isSmart }.map { "“\($0.title)”" }.sorted()
        if !smartFolders.isEmpty {
            session.record(.leftOut, at: nil, "not imported: \(counted(smartFolders.count, "smart folder")) (\(smartFolders.joined(separator: ", "))). Their notes are in their own folders.")
        }

        let wanted = library.notes.filter { session.options.importsTrashedNotes || !deleted.contains($0.key) }
        var accountFolders: [Int64: VaultPath] = [:]
        let accounts = Set(wanted.filter { !$0.isLocked }.compactMap { account(of: $0, in: library) })
        if accounts.count > 1 {
            for account in accounts.sorted() {
                let name = library.accounts[account]?.name ?? ""
                accountFolders[account] = try await session.claimFolder(named: name.isEmpty ? "Account" : name, in: session.root)
            }
        }
        for note in wanted {
            if session.isCancelled() { return }
            let title = note.title.isEmpty ? VaultFileName.untitledStem : note.title
            if note.isLocked {
                let folder = note.folder.flatMap { library.folders[$0]?.title } ?? ""
                session.record(.leftOut, at: nil, "the note “\(title)”\(folder.isEmpty ? "" : " in “\(folder)”") is locked with a password and was not imported. Remove its lock in Notes to import it.")
                continue
            }
            var place = account(of: note, in: library).flatMap { accountFolders[$0] } ?? session.root
            if deleted.contains(note.key) { place = session.folder(named: "Trash", in: place) }
            for name in folderNames(note.folder, of: library) { place = session.folder(named: name, in: place) }
            let path = try await session.claimNote(titled: title, in: place)
            let attachments = attachmentsOfNote[note.key] ?? []
            // Galleries and scans first: they say which attachments are their pages.
            for index in attachments.filter({ holdsPages(library.attachments[$0]) }) + attachments { try await planFile(index, beside: place, plan: &plan, session: &session) }
            plan.notes.append(PlannedNote(note: note, title: title, path: path, attachments: attachments))
        }
        for planned in plan.notes where !planned.note.identifier.isEmpty {
            let name = String(planned.path.name.dropLast(3))
            plan.links.notes[planned.note.identifier] = (session.linkTarget(of: planned.path), name)
        }
    }

    private static func account(of note: AppleNotesLibrary.Note, in library: AppleNotesLibrary) -> Int64? {
        note.account ?? note.folder.flatMap { library.folders[$0]?.account }
    }

    /// The most folders inside each other that are followed, as folders may name each other in a circle.
    private static let maximumFolderDepth = 32

    private static func isInRecentlyDeleted(_ folder: Int64?, of library: AppleNotesLibrary) -> Bool {
        var current = folder
        for _ in 0..<maximumFolderDepth {
            guard let key = current, let folder = library.folders[key] else { return false }
            if folder.isRecentlyDeleted { return true }
            current = folder.parent
        }
        return false
    }

    /// The names of the folder and those it is in, the outermost first, without Recently Deleted.
    private static func folderNames(_ folder: Int64?, of library: AppleNotesLibrary) -> [String] {
        var names: [String] = []
        var current = folder
        var seen: Set<Int64> = []
        while let key = current, names.count < maximumFolderDepth, seen.insert(key).inserted, let folder = library.folders[key] {
            if !folder.isRecentlyDeleted, !folder.title.isEmpty { names.append(folder.title) }
            current = folder.parent
        }
        return names.reversed()
    }

    /// Finds the file of an attachment, and the pages of a gallery, and claims a place for it beside the note.
    private static func planFile(_ index: Int, beside folder: VaultPath, plan: inout Plan, session: inout ImportSession) async throws {
        let attachment = plan.library.attachments[index]
        guard !attachment.isInline, attachment.type != tableType, attachment.type != addressType, plan.plannedFiles[index] == nil,
            !plan.pagesOfDocuments.contains(index)
        else { return }
        if holdsPages(attachment) {
            if attachment.type != galleryType { try await claimFile(index, beside: folder, plan: &plan, session: &session) }
            // The gallery's own list has its pages in their order. Pages that name the gallery themselves come after.
            do {
                if let message = try await plan.library.content(of: attachment) {
                    let listed = try AppleNotesGallery.attachments(in: message).compactMap { plan.attachments[$0] }.filter { $0 != index }
                    var pages: [Int] = []
                    var seen: Set<Int> = []
                    for page in listed + (plan.pages[index] ?? []) where seen.insert(page).inserted { pages.append(page) }
                    plan.pages[index] = pages
                }
            } catch {
                session.record(.simplified, at: nil, "the order of the pages of “\(attachment.title)” could not be read (\(reason(for: error))): they are in the order they were made.")
            }
            if let document = plan.plannedFiles[index], !document.isPreview {
                // The document of a scan holds its pages.
                plan.pagesOfDocuments.formUnion(plan.pages[index] ?? [])
                return
            }
            for page in plan.pages[index] ?? [] where plan.library.attachments[page].type != galleryType {
                try await claimFile(page, beside: folder, plan: &plan, session: &session)
            }
            if attachment.type == galleryType, !(plan.pages[index] ?? []).isEmpty { return }
        }
        try await claimFile(index, beside: folder, plan: &plan, session: &session)
    }

    /// Whether other attachments are the pages of `attachment`.
    private static func holdsPages(_ attachment: AppleNotesLibrary.Attachment) -> Bool {
        attachment.type == galleryType || attachment.type.hasPrefix(scanTypePrefix)
    }

    private static func claimFile(_ index: Int, beside folder: VaultPath, plan: inout Plan, session: inout ImportSession) async throws {
        guard plan.plannedFiles[index] == nil else { return }
        let attachment = plan.library.attachments[index]
        let media = attachment.media.flatMap { plan.library.media[$0] }
        let own = media.flatMap { plan.files.file(.media, of: $0.identifier, named: $0.fileName, generations: $0.generations) }
        let picture = plan.files.file(.fallbackImages, of: attachment.identifier, generations: attachment.generations)
        let document = plan.files.file(.fallbackDocuments, of: attachment.identifier, generations: attachment.generations)
        let drawn = attachment.type.hasPrefix(scanTypePrefix) ? document ?? picture : picture ?? document
        // A drawing is what Notes drew of it. Of any other attachment that is a stand-in for its own file.
        let isDrawing = attachment.type.hasPrefix("com.apple.paper") || attachment.type.hasPrefix("com.apple.drawing")
        let best = isDrawing ? drawn ?? own : own ?? drawn
        guard let file = best ?? plan.files.file(.previews, of: attachment.identifier, generations: []) else { return }
        var name = media?.fileName ?? ""
        if name.isEmpty || file.path != own?.path {
            let title = VaultFileName.stem(forTitle: attachment.title)
            let stem = attachment.title.isEmpty ? attachment.type.hasPrefix(scanTypePrefix) ? "Scan" : isDrawing ? "Drawing" : "Attachment" : title
            name = "\(stem).\(await pathExtension(of: file))"
        }
        let place = folder.appending("Attachments") ?? folder
        plan.plannedFiles[index] = PlannedFile(file: file, path: try await session.claimAttachment(named: name, in: place), isPreview: best == nil)
    }

    private static func pathExtension(of file: ExportFile) async -> String {
        var start: [UInt8] = []
        do {
            var reader = try await file.openReader()
            start = try await reader.read() ?? []
        } catch {
            // The copy fails as well, and says why.
        }
        return AppleNotesFiles.pathExtension(ofFileStartingWith: start) ?? PlainFilesImporter.pathExtension(of: file)
    }

    // MARK: Second pass

    private static let tableType = "com.apple.notes.table"
    private static let galleryType = "com.apple.notes.gallery"
    private static let addressType = "public.url"
    private static let scanTypePrefix = "com.apple.paper.doc"

    /// Writes a note and its files. What fails is recorded, and the other notes go on.
    private static func write(_ planned: PlannedNote, plan: Plan, session: inout ImportSession) async {
        var findings = ReaderFindings()
        var paragraphs: [AppleNotesText.Paragraph] = []
        var shown: [AppleNotesText.Attachment] = []
        do {
            if let message = try await plan.library.text(of: planned.note) {
                let text = try AppleNotesText.ofNote(message, findings: &findings)
                paragraphs = text.paragraphs
                shown = text.attachments
            } else {
                findings.add(.leftOut, "the database holds no text of this note. It may not have been downloaded from iCloud yet")
            }
        } catch {
            findings.add(.failed, "the note's text could not be read: \(reason(for: error))")
        }

        // The first line is the note's title, which its name says already.
        var title = planned.title
        if let first = paragraphs.first, first.style.kind == .title, first.isPlain {
            let line = first.plainText.trimmingSpacesAndLineBreaks()
            if line.isEmpty || oneLine(line).hasPrefix(oneLine(planned.title)) {
                if !line.isEmpty { title = line }
                paragraphs.removeFirst()
            }
        }
        var frontMatter = FrontMatter()
        if !planned.note.title.isEmpty { ImportSession.keepTitle(title, of: planned.path, in: &frontMatter) }
        if let created = planned.note.created.flatMap({ session.dateTime(secondsSince1970: $0) }) { frontMatter.set("created", to: created) }
        if let modified = planned.note.modified.flatMap({ session.dateTime(secondsSince1970: $0) }) { frontMatter.set("updated", to: modified) }
        if planned.note.isPinned { frontMatter.set("pinned", to: .checkbox(true)) }

        var fragments: [String: AppleNotesFragment] = [:]
        var written: Set<Int> = []
        for attachment in shown where fragments[attachment.identifier] == nil {
            guard let index = plan.attachments[attachment.identifier] else { continue }
            fragments[attachment.identifier] = await fragment(of: index, plan: plan, written: &written, findings: &findings, session: &session)
        }
        var converter = AppleNotesMarkdown(links: plan.links, fragments: fragments)
        var blocks = converter.blocks(of: paragraphs)
        findings.add(converter.findings)

        // What belongs to the note without a place in its text goes at its end. The pages of a gallery have their place in it.
        var unshown: [String: AppleNotesFragment] = [:]
        var places: [AppleNotesText.Paragraph] = []
        for index in planned.attachments where !written.contains(index) {
            let attachment = plan.library.attachments[index]
            guard !attachment.isInline, !attachment.identifier.isEmpty else { continue }
            unshown[attachment.identifier] = await fragment(of: index, plan: plan, written: &written, findings: &findings, session: &session)
            var style = AppleNotesText.CharacterStyle()
            style.attachment = AppleNotesText.Attachment(identifier: attachment.identifier, type: attachment.type)
            places.append(AppleNotesText.Paragraph(style: AppleNotesText.ParagraphStyle(), pieces: [AppleNotesText.Piece(text: "\u{FFFC}", style: style)]))
        }
        if !places.isEmpty {
            findings.add(.simplified, "attachments the note holds without showing them in its text were added at its end")
            var converter = AppleNotesMarkdown(links: plan.links, fragments: unshown)
            blocks += converter.blocks(of: places)
            findings.add(converter.findings)
        }
        do {
            try await session.writeNote(frontMatter, body: MarkdownWriter.markdown(for: blocks), at: planned.path)
        } catch {
            findings.add(.failed, "the note could not be written: \(ImportReport.text(describing: error))")
        }
        session.record(findings, at: planned.path)
        for index in written.sorted() {
            if let file = plan.plannedFiles[index], !plan.pagesOfDocuments.contains(index) { await session.copy(file.file, to: file.path) }
        }
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// What the attachment at `index` is written as. Those it writes, itself and the pages of a gallery, join `written`.
    private static func fragment(of index: Int, plan: Plan, written: inout Set<Int>, findings: inout ReaderFindings,
                                 session: inout ImportSession) async -> AppleNotesFragment {
        written.insert(index)
        let attachment = plan.library.attachments[index]
        if attachment.isInline { return inlineFragment(of: attachment, plan: plan, findings: &findings, session: &session) }
        switch attachment.type {
        case tableType: return await tableFragment(of: attachment, plan: plan, findings: &findings, session: &session)
        case addressType:
            guard case .address(let address) = WebReference.outside(attachment.address) else { break }
            let title = oneLine(attachment.title)
            return .inline([.link(destination: address, label: [.text(title.isEmpty ? address : title)])])
        default: break
        }

        var embeds: [MarkdownInline] = []
        func embed(_ page: Int) {
            guard let file = plan.plannedFiles[page] else { return }
            if file.isPreview { findings.add(.simplified, "a file missing beside the database was replaced by the small preview Notes keeps of it (\(file.path.name))") }
            if !embeds.isEmpty { embeds.append(.lineBreak) }
            embeds.append(session.wikiLink(to: file.path, isEmbed: true))
        }
        embed(index)
        if embeds.isEmpty || attachment.type == galleryType {
            for page in plan.pages[index] ?? [] {
                written.insert(page)
                let isFirst = embeds.isEmpty
                if plan.plannedFiles[page] == nil {
                    if !isFirst { embeds.append(.lineBreak) }
                    embeds.append(missing(plan.library.attachments[page], plan: plan, findings: &findings))
                } else {
                    embed(page)
                }
            }
        } else {
            let pages = plan.pages[index] ?? []
            for page in pages { written.insert(page) }
            if !pages.isEmpty { findings.add(.simplified, "a scan was written as its document alone, not the pictures of its pages too") }
        }
        if embeds.isEmpty { return .inline([missing(attachment, plan: plan, findings: &findings)]) }
        let transcript = attachment.transcript.trimmingSpacesAndLineBreaks()
        let below: [MarkdownBlock] = transcript.isEmpty ? []
            : [.callout(type: "quote", title: [.text("Transcript")], folding: .folded, body: [.paragraph(PlainText.inlines(ExportText.withLineFeeds(transcript)))])]
        return .files(embeds, below)
    }

    /// The mark in the place of an attachment whose file is not beside the database.
    private static func missing(_ attachment: AppleNotesLibrary.Attachment, plan: Plan, findings: inout ReaderFindings) -> MarkdownInline {
        let fileName = attachment.media.flatMap { plan.library.media[$0]?.fileName } ?? ""
        let name = !fileName.isEmpty ? fileName : attachment.title.isEmpty ? attachment.type : attachment.title
        if attachment.media != nil {
            findings.add(.leftOut, "a picture or file that is not beside the database was marked in its place (\(name)). It may not have been downloaded from iCloud yet")
        } else {
            findings.add(.leftOut, "an attachment without a file or picture this importer can read was marked in its place (\(attachment.type))")
        }
        return .emphasis([.text("(not in the library: \(name))")])
    }

    private static func inlineFragment(of attachment: AppleNotesLibrary.Attachment, plan: Plan, findings: inout ReaderFindings,
                                       session: inout ImportSession) -> AppleNotesFragment {
        let text = attachment.shownText
        switch attachment.type.dropFirst(AppleNotesLibrary.inlineTypePrefix.count) {
        case "hashtag":
            guard let tag = session.tags([text.isEmpty ? attachment.token : text]).first else { return .inline([.text(text)]) }
            return .inline([.markdown("#" + tag)])
        case "link": return .inline(plan.links.link(to: attachment.token, label: text.isEmpty ? [] : [.text(text)], findings: &findings))
        case "mention": return .inline([.text(text)])
        // A sum's result (`= 5`) and the formula of a graph, between marks of the writing direction.
        case "calculateresult", "calculategraphexpression": return .inline([.text(text.trimming(anyOf: "\u{200E}\u{200F}"))])
        default:
            findings.add(.simplified, "an attachment of a kind this importer does not know (\(attachment.type)) was written as its text")
            return .inline([.text(text)])
        }
    }

    private static func tableFragment(of attachment: AppleNotesLibrary.Attachment, plan: Plan, findings: inout ReaderFindings,
                                      session: inout ImportSession) async -> AppleNotesFragment {
        do {
            guard let message = try await plan.library.content(of: attachment) else { throw ReportedError("the database does not hold its cells") }
            let table = try AppleNotesTable(message, findings: &findings)
            guard let columnCount = table.rows.first?.count, columnCount > 0 else { return .inline([]) }
            var fragments: [String: AppleNotesFragment] = [:]
            for text in table.rows.joined().compactMap({ $0 }) {
                for inner in text.attachments where inner.type.hasPrefix(AppleNotesLibrary.inlineTypePrefix) {
                    guard let index = plan.attachments[inner.identifier] else { continue }
                    fragments[inner.identifier] = inlineFragment(of: plan.library.attachments[index], plan: plan, findings: &findings, session: &session)
                }
            }
            var converter = AppleNotesMarkdown(links: plan.links, fragments: fragments)
            var rows: [[[MarkdownInline]]] = []
            for row in table.rows {
                var cells: [[MarkdownInline]] = []
                for text in row { cells.append(text.map { converter.cell($0) } ?? []) }
                rows.append(cells)
            }
            findings.add(converter.findings)
            if table.runsRightToLeft { findings.add(.simplified, "a table that runs from right to left has its first column on the left, as Markdown has no direction") }
            return .block(.table(header: rows[0], rows: Array(rows.dropFirst())))
        } catch {
            findings.add(.failed, "a table could not be read and was marked in its place: \(reason(for: error))")
            return .inline([.emphasis([.text("(table not read)")])])
        }
    }

    // MARK: What is left

    /// Reports the files of notes that were not imported, and those no note names.
    private static func reportUnread(_ plan: Plan, session: inout ImportSession) async throws {
        guard !session.wasCancelled else { return }
        let copied = Set(plan.plannedFiles.values.map { $0.file.path })
        let count = plan.files.mediaPaths.filter { !copied.contains($0) }.count
        if count > 0 { session.record(.leftOut, at: nil, "not copied: \(counted(count, "picture or file")) that no imported note shows.") }
    }
}
