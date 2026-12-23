/**
 * File: OneNoteImporter.swift
 * ---------------------------
 * Layer: Note apps
 * Description: Imports sections of Microsoft OneNote (`.one`) into a vault: a folder for each section, a note for each
 *              page, subpages in a folder named after their page, and the pictures, files and recordings beside them.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore

/// Imports the sections of OneNote in an export: a notebook's zip or folder, any zip or folder of `.one` files, or
/// one of them alone. The files are read as Microsoft's Open Specifications describe them, on a disk and as downloaded.
///
/// A section protected with a password is encrypted. It is reported by its name, and the import asks for no password.
public enum OneNoteImporter {
    private static let sectionExtension = "one"
    private static let tableOfContentsExtension = "onetoc2"
    private static let packageExtension = "onepkg"
    /// Where OneNote keeps deleted sections and pages in a notebook's folder.
    private static let recycleBinName = "onenote_recyclebin"

    private static let hint = "Choose sections of a notebook, files that end in .one: OneNote on Windows exports one with File, Export, Section, OneNote 2010-2016 Section. "
        + "A folder of them can be chosen too, or the zip that OneNote for the web makes of a notebook where it offers Export notebook."
    private static let packageReason = "a OneNote package (.onepkg) is packed as a Windows cabinet, which is not read. In OneNote on Windows, export each section "
        + "instead (File, Export, Section, OneNote 2010-2016 Section), or open the package on Windows as a .cab file and choose the .one files in it"

    /// A section of the export.
    private struct PlannedSection {
        var file: ExportFile
        /// The section in OneNote, with the groups it is in.
        var name: String
        /// Its bytes, where they were copied to be read.
        var copy: (any RandomAccessSource)?
        var pages: [PlannedPage] = []
        /// The files its pages show, in their order, each once.
        var files: [PlannedFile] = []
        var knownFiles: Set<OneNoteStoredFile> = []
        /// How many bytes of the section those files are.
        var fileByteCount: UInt64 = 0
    }

    /// What the first pass finds, for the second to write.
    private struct Plan {
        /// The files of the export, by their paths in lowercase.
        var files: [String: ExportFile] = [:]
        var sections: [PlannedSection] = []
        var links = OneNoteLinks()
        /// The files of the export that are read or copied.
        var usedFiles: Set<String> = []
        /// The folder of each group of sections, by its path in the notebook.
        var folders: [[String]: VaultPath] = [:]
        var pagePaths: [(identifier: OneNoteGUID, path: VaultPath)] = []
        var deletedPageCount = 0
    }

    private struct PlannedPage {
        var space: OneNoteIdentifier
        var metadata: OneNotePropertySet
        var title: String
        var path: VaultPath
    }

    private struct PlannedFile {
        var stored: OneNoteStoredFile
        /// The file beside the section, `nil` for one in it.
        var file: ExportFile?
        var path: VaultPath
    }

    /// A page as the first pass finds it.
    private struct FoundPage {
        var space: OneNoteIdentifier
        var metadata: OneNotePropertySet
        var title: String
        var level: Int
        var isDeleted: Bool
        var identifier: OneNoteGUID?
        var files: [OneNoteFileUse]
    }

    /// The kinds of files an export of OneNote holds.
    enum FileKind {
        case section
        case tableOfContents
        case package
    }

    /// Which of them `file` is, by the bytes it starts with, `nil` for any other file.
    static func kind(of file: ExportFile) async -> FileKind? {
        var start: [UInt8] = []
        do {
            var reader = try await file.openReader()
            while start.count < OneNoteSectionFile.recognisedByteCount, let piece = try await reader.read() { start += piece.prefix(OneNoteSectionFile.recognisedByteCount) }
        } catch {
            return nil
        }
        switch OneNoteSectionFile.kind(ofFileStartingWith: start) {
        case .section?: return .section
        case .tableOfContents?: return .tableOfContents
        // "MSCF", the start of a cabinet.
        case nil: return PlainFilesImporter.pathExtension(of: file) == packageExtension && start.starts(with: [0x4D, 0x53, 0x43, 0x46]) ? .package : nil
        }
    }

    /// Whether `file` is named as a file of OneNote is.
    static func isNamedAsOneNote(_ file: ExportFile) -> Bool {
        [sectionExtension, tableOfContentsExtension, packageExtension].contains(PlainFilesImporter.pathExtension(of: file))
    }

    /// Imports the sections in `tree` into `destination`. `temporaryStorage` holds a section while it is read when `tree` is
    /// a zip, a file of which cannot be read by range.
    public static func importExport(_ tree: ExportFileTree, into destination: any ImportDestination, options: AppImportOptions,
                                    temporaryStorage: any TemporaryStorage) async throws -> AppImportResult {
        let files = tree.files.filter { !ExportFileTree.isMacOSMetadata($0.pathComponents) }
        var candidates = files.filter { isNamedAsOneNote($0) }
        if candidates.isEmpty { candidates = files }
        var sections: [ExportFile] = []
        var tablesOfContents = 0
        var packages: [ExportFile] = []
        var unread: [ExportFile] = []
        for file in candidates {
            switch await kind(of: file) {
            case .section?: sections.append(file)
            case .tableOfContents?: tablesOfContents += 1
            case .package?: packages.append(file)
            case nil: unread.append(file)
            }
        }
        if sections.isEmpty, !packages.isEmpty { throw AppImportError.unsupported("This is " + packageReason + ".") }
        guard !sections.isEmpty else {
            throw AppImportError.nothingToImport(format: "OneNote", hint: tablesOfContents > 0 ? "It holds only a notebook's table of contents, not its sections. " + hint : hint)
        }

        var session = try await ImportSession(format: "OneNote", tree: tree, destination: destination, options: options)
        for file in packages { session.record(.leftOut, at: nil, "\(file.origin) was not imported: \(packageReason).") }
        for file in unread where isNamedAsOneNote(file) {
            session.record(.failed, at: nil, "\(file.origin) is named as a file of OneNote but does not start as one: it is damaged, or of a version before OneNote 2010.")
        }
        if tablesOfContents > 0 {
            session.record(.simplified, at: nil, "the order and the colors of the sections, in \(counted(tablesOfContents, "table")) of contents (.onetoc2), were left out: the published format does not say how they are kept.")
        }

        var plan = Plan()
        for file in files { plan.files[ExportPaths.key(file.pathComponents)] = file }
        plan.usedFiles = Set((sections + packages + unread).map { $0.path })
        for section in sections {
            if session.isCancelled() { break }
            try await planSection(section, plan: &plan, temporaryStorage: temporaryStorage, session: &session)
        }
        if plan.deletedPageCount > 0 { session.record(.leftOut, at: nil, "not imported: \(counted(plan.deletedPageCount, "page")) in the notebook's recycle bin.") }
        // A page copied to another section keeps its identifier there, and a link leads to the first.
        for (identifier, path) in plan.pagePaths where plan.links.pages[identifier] == nil {
            plan.links.pages[identifier] = (session.linkTarget(of: path), String(path.name.dropLast(3)))
        }

        let pageCount = plan.sections.reduce(0) { $0 + $1.pages.count }
        var doneCount = 0
        for section in plan.sections {
            if session.isCancelled() { break }
            await write(section, links: plan.links, doneCount: &doneCount, pageCount: pageCount, temporaryStorage: temporaryStorage, session: &session)
        }
        let others = files.filter { !plan.usedFiles.contains($0.path) && !isNamedAsOneNote($0) }
        if !others.isEmpty, !session.wasCancelled {
            let names = others.prefix(10).map { $0.path }.joined(separator: ", ") + (others.count > 10 ? " and \(others.count - 10) more" : "")
            session.record(.leftOut, at: nil, "not imported: \(counted(others.count, "file")) that no page of these sections shows (\(names)).")
        }
        return try await session.finish()
    }

    // MARK: First pass

    /// How many sections copied out of a zip are kept open between the passes. More are copied again.
    private static let maximumCopyCount = 64

    /// Reads the pages of a section and claims a place for each and for its files, so that every link is written knowing
    /// where it leads.
    private static func planSection(_ file: ExportFile, plan: inout Plan, temporaryStorage: any TemporaryStorage, session: inout ImportSession) async throws {
        var groups = Array(file.pathComponents.dropLast())
        let isInRecycleBin = groups.contains { $0.lowercased() == recycleBinName }
        groups.removeAll { $0.lowercased() == recycleBinName }
        let stem = fileStem(file.name)
        var planned = PlannedSection(file: file, name: (groups + [stem]).joined(separator: "/"))
        var found: [FoundPage] = []
        var displayName: String?
        let source: any RandomAccessSource
        do {
            source = try await file.randomAccessSource(temporaryStorage: temporaryStorage)
            var section = try await OneNoteSectionFile.open(source)
            guard let listed = try await pages(of: &section) else {
                session.record(.leftOut, at: nil, "the section “\(planned.name)” is protected with a password and was not imported. Remove its password in OneNote and export it again to import it.")
                return
            }
            displayName = listed.name
            if listed.pages.isEmpty { session.record(.simplified, at: nil, "the section “\(planned.name)” has no page.") }
            found = await read(listed.pages, of: &section, named: planned.name, session: &session)
            for problem in section.problems { session.record(.simplified, at: nil, "the section “\(planned.name)”: \(problem).") }
        } catch {
            session.record(.failed, at: nil, "the section “\(planned.name)” could not be read: \(ImportReport.text(describing: error)).")
            return
        }
        if !file.isReadInPlace, plan.sections.filter({ $0.copy != nil }).count < maximumCopyCount { planned.copy = source }

        for isDeleted in [false, true] {
            let pages = found.filter { ($0.isDeleted || isInRecycleBin) == isDeleted }
            if pages.isEmpty { continue }
            if isDeleted, !session.options.importsTrashedNotes {
                plan.deletedPageCount += pages.count
                continue
            }
            let above = try await claimFolders((isDeleted ? ["Trash"] : []) + groups, known: &plan.folders, session: &session)
            let folder = try await session.claimFolder(named: displayName ?? stem, in: above)
            // The pages the next one may be below: a subpage is in the folder named after its page.
            var parents: [(level: Int, folder: VaultPath)] = []
            for (index, page) in pages.enumerated() {
                while let last = parents.last, last.level >= page.level { parents.removeLast() }
                let place = parents.last?.folder ?? folder
                let title = page.title.isEmpty ? VaultFileName.untitledStem : page.title
                let path: VaultPath
                if index + 1 < pages.count, pages[index + 1].level > page.level {
                    let claimed = try await session.claimNoteWithFolder(titled: title, in: place)
                    path = claimed.note
                    parents.append((page.level, claimed.folder))
                } else {
                    path = try await session.claimNote(titled: title, in: place)
                }
                planned.pages.append(PlannedPage(space: page.space, metadata: page.metadata, title: page.title, path: path))
                if let identifier = page.identifier { plan.pagePaths.append((identifier, path)) }
                for use in page.files { try await claim(use, in: source, beside: place, of: &planned, plan: &plan, session: &session) }
            }
        }
        plan.sections.append(planned)
    }

    private static func fileStem(_ name: String) -> String {
        String(name[..<(name.lastIndex(of: ".") ?? name.endIndex)])
    }

    /// The folders of a section's groups, each made once.
    private static func claimFolders(_ names: [String], known: inout [[String]: VaultPath], session: inout ImportSession) async throws -> VaultPath {
        var folder = session.root
        for index in names.indices {
            let path = Array(names[...index])
            if let claimed = known[path] {
                folder = claimed
            } else {
                folder = try await session.claimFolder(named: names[index], in: folder)
                known[path] = folder
            }
        }
        return folder
    }

    /// The object spaces of a section's pages in their order, with what the section says of each. `nil` when it is encrypted.
    private static func pages(of section: inout OneNoteSectionFile) async throws -> (name: String?, pages: [(space: OneNoteIdentifier, metadata: OneNotePropertySet)])? {
        guard let root = try await section.objectSpace(section.rootSpace) else { throw ReportedError("its list of pages is missing") }
        if root.isEncrypted { return nil }
        guard let identifier = root.roots[OneNoteObjectSpace.contentRole], let node = root.objects[identifier], node.kind == OneNoteKind.section else {
            throw ReportedError("its list of pages is missing")
        }
        let name = try await OneNotePageReader.root(OneNoteObjectSpace.metadataRole, of: root, in: &section).text(OneNoteProperty.sectionDisplayName)
        var pages: [(space: OneNoteIdentifier, metadata: OneNotePropertySet)] = []
        // Each once, also when a damaged section names one again.
        var seen: Set<OneNoteIdentifier> = []
        for identifier in try await section.properties(of: node, in: root).objects(OneNoteProperty.elementChildNodes) where seen.insert(identifier).inserted {
            guard let object = root.objects[identifier], object.kind == OneNoteKind.pageSeries else { throw ReportedError("its list of pages is damaged") }
            let series = try await section.properties(of: object, in: root)
            let metadata = series.objectsInPlace(OneNoteProperty.metaDataObjectsAboveGraphSpace)
            for (index, space) in series.spaces(OneNoteProperty.childGraphSpaceElementNodes).enumerated() where seen.insert(space).inserted {
                var properties = OneNotePropertySet()
                if index < metadata.count, let object = root.objects[metadata[index]] {
                    do {
                        properties = try await section.properties(of: object, in: root)
                    } catch {
                        // The page has a record of its own that says the same.
                    }
                }
                pages.append((space, properties))
            }
        }
        return (name, pages)
    }

    /// Reads each page for its title, its place and its files. One that cannot be read is recorded.
    private static func read(_ pages: [(space: OneNoteIdentifier, metadata: OneNotePropertySet)], of section: inout OneNoteSectionFile, named sectionName: String,
                             session: inout ImportSession) async -> [FoundPage] {
        var found: [FoundPage] = []
        for (index, listed) in pages.enumerated() {
            if session.isCancelled() { return found }
            let title = listed.metadata.text(OneNoteProperty.cachedTitleString) ?? ""
            let name = "the page \(title.isEmpty ? "number \(index + 1)" : "“\(title)”") of the section “\(sectionName)”"
            do {
                guard let space = try await section.objectSpace(listed.space) else { throw ReportedError("it is not in the section's file") }
                guard !space.isEncrypted else {
                    session.record(.leftOut, at: nil, "\(name) is protected with a password and was not imported.")
                    continue
                }
                let page = try await OneNotePageReader.page(in: space, metadata: listed.metadata, of: &section)
                if page.isConflictPage {
                    session.record(.leftOut, at: nil, "\(name) is a conflict page and was not imported.")
                    continue
                }
                found.append(FoundPage(space: listed.space, metadata: listed.metadata, title: page.title, level: page.level, isDeleted: page.isDeleted,
                                       identifier: page.identifier, files: page.storedFiles))
            } catch {
                session.record(.failed, at: nil, "\(name) could not be read: \(ImportReport.text(describing: error)).")
            }
        }
        return found
    }

    /// Finds a file a page shows and claims a place for it beside the page, once for the section.
    private static func claim(_ use: OneNoteFileUse, in source: any RandomAccessSource, beside folder: VaultPath, of section: inout PlannedSection, plan: inout Plan,
                              session: inout ImportSession) async throws {
        if case .missing = use.file { return }
        guard section.knownFiles.insert(use.file).inserted else { return }
        var file: ExportFile?
        switch use.file {
        case .missing: return
        case .beside(let name):
            // `Section_onefiles`, in the folder of `Section.one` (MS-ONESTORE 2.5.27).
            guard let beside = plan.files[ExportPaths.key(section.file.pathComponents.dropLast() + [fileStem(section.file.name) + "_onefiles", name])] else { return }
            plan.usedFiles.insert(beside.path)
            file = beside
        case .inside(let range):
            // No two files share their bytes, so together they are no larger than the section.
            guard range.count <= source.size, section.fileByteCount <= source.size - range.count else {
                session.recordOnce(.failed, "the section “\(section.name)” names files that lie over each other: it is damaged, and some were left out.")
                return
            }
            section.fileByteCount += range.count
        }
        let start = await firstBytes(of: use.file, file: file, in: source)
        let place = folder.appending("Attachments") ?? folder
        section.files.append(PlannedFile(stored: use.file, file: file, path: try await session.claimAttachment(named: fileName(use.name, startingWith: start), in: place)))
    }

    private static func firstBytes(of stored: OneNoteStoredFile, file: ExportFile?, in source: any RandomAccessSource) async -> [UInt8] {
        do {
            if case .inside(let range) = stored { return try await source.read(at: range.offset, count: Int(min(range.count, 64))) }
            guard var reader = try await file?.openReader() else { return [] }
            return Array((try await reader.read() ?? []).prefix(64))
        } catch {
            // The copy fails as well, and says why.
            return []
        }
    }

    /// The name of a file or picture: its own, with the extension of what it is where it has none.
    private static func fileName(_ name: String, startingWith start: [UInt8]) -> String {
        let last = name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        if ImportSession.cleanedFileName(last).pathExtension != nil { return last }
        return (last.isEmpty ? "Picture" : last) + "." + (pathExtension(ofFileStartingWith: start) ?? "bin")
    }

    /// The formats of pictures Obsidian and most apps cannot show.
    private static let unshownExtensions = ["emf", "wmf", "tif"]

    private static func pathExtension(ofFileStartingWith bytes: [UInt8]) -> String? {
        if let known = AppleNotesFiles.pathExtension(ofFileStartingWith: bytes) { return known }
        if bytes.starts(with: Array("GIF8".utf8)) { return "gif" }
        if bytes.starts(with: Array("BM".utf8)) { return "bmp" }
        if bytes.starts(with: [0x49, 0x49, 0x2A, 0x00]) || bytes.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) { return "tif" }
        if bytes.starts(with: [0xD7, 0xCD, 0xC6, 0x9A]) { return "wmf" }
        if bytes.count >= 44, bytes[40..<44].elementsEqual(Array(" EMF".utf8)) { return "emf" }
        return nil
    }

    // MARK: Second pass

    /// Writes the notes of a section and the files they show. What fails is recorded, and the others go on.
    private static func write(_ planned: PlannedSection, links: OneNoteLinks, doneCount: inout Int, pageCount: Int, temporaryStorage: any TemporaryStorage,
                              session: inout ImportSession) async {
        guard !planned.pages.isEmpty else { return }
        var links = links
        for file in planned.files { links.files[file.stored] = session.linkTarget(of: file.path) }
        let source: any RandomAccessSource
        var section: OneNoteSectionFile
        do {
            if let copy = planned.copy { source = copy } else { source = try await planned.file.randomAccessSource(temporaryStorage: temporaryStorage) }
            section = try await OneNoteSectionFile.open(source)
        } catch {
            session.record(.failed, at: nil, "the section “\(planned.name)” could not be read a second time, and its \(counted(planned.pages.count, "page")) were not imported: "
                + "\(ImportReport.text(describing: error)).")
            return
        }
        for page in planned.pages {
            if session.isCancelled() { return }
            await write(page, of: &section, links: links, session: &session)
            doneCount += 1
            session.options.progress?(doneCount, pageCount)
        }
        for file in planned.files {
            if session.isCancelled() { return }
            var copied = file.file
            if case .inside(let range) = file.stored, let slice = SliceRandomAccessSource(base: source, offset: range.offset, size: range.count) {
                copied = ExportFile(pathComponents: [file.path.name], size: range.count, origin: "\(file.path.name) in \(planned.file.origin)") { SourceReader(source: slice) }
            }
            guard let copied else { continue }
            if unshownExtensions.contains(PlainFilesImporter.pathExtension(of: copied)) {
                session.record(.simplified, at: file.path, "a picture in a format few apps show was copied as it is")
            }
            await session.copy(copied, to: file.path)
        }
    }

    private static func write(_ planned: PlannedPage, of section: inout OneNoteSectionFile, links: OneNoteLinks, session: inout ImportSession) async {
        do {
            guard let space = try await section.objectSpace(planned.space) else { throw ReportedError("it is not in the section's file") }
            let page = try await OneNotePageReader.page(in: space, metadata: planned.metadata, of: &section)
            var frontMatter = FrontMatter()
            if !page.title.isEmpty { ImportSession.keepTitle(page.title, of: planned.path, in: &frontMatter) }
            if let created = page.created.flatMap({ session.dateTime(secondsSince1970: $0) }) { frontMatter.set("created", to: created) }
            if let modified = page.modified.flatMap({ session.dateTime(secondsSince1970: $0) }) { frontMatter.set("updated", to: modified) }
            if let author = page.author { frontMatter.set("author", to: .text(author)) }

            var links = links
            for label in page.tagLabels.sorted() { links.tags[label] = session.tags([label]).first }
            let secondsAhead = session.options.secondsAheadOfUTC
            var converter = OneNoteMarkdown(links: links) { seconds in
                CivilDateTime(secondsSince1970: seconds + Int64(secondsAhead?(seconds) ?? 0))?.dateText
            }
            let blocks = converter.blocks(of: page.items)
            var findings = page.findings
            findings.add(converter.findings)
            if page.conflictPageCount > 0 {
                findings.add(.leftOut, "\(counted(page.conflictPageCount, "conflict page")) OneNote keeps of this page \(page.conflictPageCount == 1 ? "was" : "were") not imported")
            }
            session.record(findings, at: planned.path)
            if page.hasEarlierVersions { session.recordOnce(.leftOut, "earlier versions of pages were not imported.") }
            try await session.writeNote(frontMatter, body: MarkdownWriter.markdown(for: blocks), at: planned.path)
        } catch {
            session.record(.failed, at: planned.path, "the note could not be written: \(ImportReport.text(describing: error)).")
        }
    }
}
