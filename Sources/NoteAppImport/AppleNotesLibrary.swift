/**
 * File: AppleNotesLibrary.swift
 * -----------------------------
 * Layer: Note apps
 * Description: The accounts, folders, notes and attachments in the database of Apple's Notes, read from its tables by
 *              the names of their columns, which carry other numbers in each version of macOS.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore

/// What `NoteStore.sqlite` holds, without the notes' texts and tables, which are read one by one when their turn comes.
///
/// Apple describes none of it. The database is Core Data's: one table, `ZICCLOUDSYNCINGOBJECT`, holds accounts, folders,
/// notes and attachments alike, each row numbered by the entity it is, whose names are in `Z_PRIMARYKEY`.
struct AppleNotesLibrary: Sendable {
    struct Account: Sendable {
        var name: String
    }

    struct Folder: Sendable {
        var title: String
        var identifier: String
        var parent: Int64?
        var account: Int64?
        /// 0 for a folder, 1 for Recently Deleted.
        var type: Int64
        var isSmart: Bool

        var isRecentlyDeleted: Bool {
            type == 1 || identifier.hasPrefix("TrashFolder")
        }
    }

    struct Note: Sendable {
        var key: Int64
        var identifier: String
        var title: String
        var folder: Int64?
        var account: Int64?
        var created: Int64?
        var modified: Int64?
        var isPinned: Bool
        var isLocked: Bool
        var isMarkedForDeletion: Bool
        /// Where the note's text is, `nil` when the database holds none.
        var textPlace: SQLiteRowPlace?
    }

    struct Attachment: Sendable {
        var key: Int64
        var identifier: String
        /// The uniform type identifier, in lowercase (`public.jpeg`, `com.apple.notes.table`).
        var type: String
        var note: Int64?
        /// The gallery or scan the attachment is a page of.
        var parent: Int64?
        var media: Int64?
        var title: String
        var address: String
        /// What an attachment inside a line of text shows, such as a tag.
        var shownText: String
        /// What an attachment inside a line of text stands for, such as the address of a note.
        var token: String
        var generations: [String]
        /// The words recognised in a recording.
        var transcript: String
        var place: SQLiteRowPlace

        /// Whether it stands inside a line of text: a tag, a mention, a link to a note, a sum's result.
        var isInline: Bool {
            type.hasPrefix(AppleNotesLibrary.inlineTypePrefix)
        }
    }

    struct Media: Sendable {
        var identifier: String
        var fileName: String
        var generations: [String]
    }

    static let inlineTypePrefix = "com.apple.notes.inlinetextattachment."

    private(set) var accounts: [Int64: Account] = [:]
    private(set) var folders: [Int64: Folder] = [:]
    /// The notes, in the order they were made.
    private(set) var notes: [Note] = []
    /// The attachments, in the order they were made.
    private(set) var attachments: [Attachment] = []
    private(set) var media: [Int64: Media] = [:]
    /// The rows of notes that hold neither a title, nor a text, nor a folder: what is left of notes deleted long ago.
    private(set) var emptyNoteCount = 0
    /// What of the tables could not be read, in sentences.
    private(set) var problems: [String] = []

    private let file: SQLiteFile
    private let objects: SQLiteTable
    private let texts: SQLiteTable?

    // MARK: Reading

    /// The library in the database `file`.
    static func read(_ file: SQLiteFile) async throws -> AppleNotesLibrary {
        let (tables, damage) = try await file.tables()
        guard let objects = tables.first(where: { $0.name.uppercased() == "ZICCLOUDSYNCINGOBJECT" }) else {
            throw AppImportError.unsupported("NoteStore.sqlite holds no table of notes this importer knows"
                + (damage.count > 0 ? ": it is damaged (\(damage.reason))." : ". It may be of a version of Notes before iOS 9 and OS X 10.11."))
        }
        guard let entities = tables.first(where: { $0.name.uppercased() == "Z_PRIMARYKEY" }) else {
            throw AppImportError.unsupported("NoteStore.sqlite lacks the table that tells its notes from its folders (Z_PRIMARYKEY).")
        }
        var library = AppleNotesLibrary(file: file, objects: objects, texts: tables.first(where: { $0.name.uppercased() == "ZICNOTEDATA" }))
        library.note(damage, in: "the list of tables")
        let kinds = await library.readKinds(entities)
        await library.readObjects(kinds: kinds)
        await library.readTextPlaces()
        if let joined = library.folderOfNotesTable(tables) { await library.readFolders(joined) }
        return library
    }

    private init(file: SQLiteFile, objects: SQLiteTable, texts: SQLiteTable?) {
        self.file = file
        self.objects = objects
        self.texts = texts
    }

    private mutating func note(_ damage: SQLiteDamage, in name: String) {
        guard damage.count > 0 else { return }
        problems.append("\(counted(damage.count, "damaged part")) of \(name) in NoteStore.sqlite could not be read (\(damage.reason)): what it held is missing.")
    }

    private enum Kind {
        case account, folder, note, attachment, media, other
    }

    /// What the rows of each entity number are, told by the entity's name or that of the entity it is a kind of. The
    /// numbers differ from one version of Notes to the next.
    private mutating func readKinds(_ table: SQLiteTable) async -> [Int64: Kind] {
        var columns = NamedColumns(table)
        let number = columns.add("Z_ENT", isNumbered: false), name = columns.add("Z_NAME", isNumbered: false)
        let parent = columns.add("Z_SUPER", isNumbered: false)
        var entities: [Int64: (name: String, parent: Int64)] = [:]
        var scan = SQLiteTableScan(file: file, table: table, columns: columns.wanted)
        while let row = await scan.next() {
            guard let key = row.integer(number) else { continue }
            entities[key] = (row.text(name), row.integer(parent) ?? 0)
        }
        note(scan.damage, in: "the table Z_PRIMARYKEY")
        var kinds: [Int64: Kind] = [:]
        for key in entities.keys {
            var current = key
            // No model nests its entities this deep.
            for _ in 0..<16 {
                guard let entity = entities[current] else { break }
                switch entity.name.uppercased() {
                case "ICACCOUNT": kinds[key] = .account
                case "ICFOLDER": kinds[key] = .folder
                case "ICNOTE": kinds[key] = .note
                case "ICATTACHMENT", "ICINLINEATTACHMENT", "ICBASEATTACHMENT": kinds[key] = .attachment
                case "ICMEDIA": kinds[key] = .media
                default:
                    current = entity.parent
                    continue
                }
                break
            }
        }
        return kinds
    }

    private mutating func readObjects(kinds: [Int64: Kind]) async {
        var columns = NamedColumns(objects)
        let key = columns.add("Z_PK", isNumbered: false), entity = columns.add("Z_ENT", isNumbered: false)
        let identifier = columns.add("ZIDENTIFIER"), title = columns.add("ZTITLE"), name = columns.add("ZNAME")
        let account = columns.add("ZACCOUNT"), owner = columns.add("ZOWNER"), folder = columns.add("ZFOLDER"), parent = columns.add("ZPARENT")
        let folderType = columns.add("ZFOLDERTYPE"), query = columns.add("ZSMARTFOLDERQUERYJSON")
        let text = columns.add("ZNOTEDATA"), snippet = columns.add("ZSNIPPET")
        let created = columns.add("ZCREATIONDATE"), modified = columns.add("ZMODIFICATIONDATE")
        let isPinned = columns.add("ZISPINNED"), isLocked = columns.add("ZISPASSWORDPROTECTED"), isDeleted = columns.add("ZMARKEDFORDELETION")
        let type = columns.add("ZTYPEUTI"), note = columns.add("ZNOTE"), parentAttachment = columns.add("ZPARENTATTACHMENT")
        let mediaKey = columns.add("ZMEDIA"), fileName = columns.add("ZFILENAME"), userTitle = columns.add("ZUSERTITLE"), address = columns.add("ZURLSTRING")
        let shownText = columns.add("ZALTTEXT"), token = columns.add("ZTOKENCONTENTIDENTIFIER"), words = columns.add("ZADDITIONALINDEXABLETEXT")
        let generations = ["ZGENERATION", "ZFALLBACKIMAGEGENERATION", "ZFALLBACKPDFGENERATION"].map { columns.add($0) }

        var scan = SQLiteTableScan(file: file, table: objects, columns: columns.wanted)
        while let row = await scan.next() {
            guard let number = row.integer(key), let kind = row.integer(entity).flatMap({ kinds[$0] }) else { continue }
            switch kind {
            case .account: accounts[number] = Account(name: row.text(name))
            case .folder:
                folders[number] = Folder(title: row.text(title), identifier: row.text(identifier), parent: row.integer(parent),
                                         account: row.integer(account) ?? row.integer(owner), type: row.integer(folderType) ?? 0,
                                         isSmart: !row.text(query).isEmpty)
            case .note:
                let found = Note(key: number, identifier: row.text(identifier).uppercased(), title: row.text(title).trimmingSpacesAndLineBreaks(),
                                 folder: row.integer(folder), account: row.integer(account), created: row.moment(created), modified: row.moment(modified),
                                 isPinned: row.isTrue(isPinned), isLocked: row.isTrue(isLocked),
                                 isMarkedForDeletion: row.isTrue(isDeleted))
                guard !found.title.isEmpty || found.folder != nil || row.integer(text) != nil || !row.text(snippet).isEmpty else {
                    emptyNoteCount += 1
                    continue
                }
                notes.append(found)
            case .attachment:
                // One taken out of its note waits for its removal.
                guard !row.isTrue(isDeleted) else { continue }
                let kindOfFile = row.text(type).lowercased()
                let given = row.text(userTitle)
                attachments.append(Attachment(key: number, identifier: row.text(identifier).uppercased(), type: kindOfFile, note: row.integer(note),
                                              parent: row.integer(parentAttachment), media: row.integer(mediaKey), title: given.isEmpty ? row.text(title) : given,
                                              address: row.text(address), shownText: row.text(shownText), token: row.text(token),
                                              generations: generations.map { row.text($0) }.filter { !$0.isEmpty },
                                              transcript: kindOfFile.contains(text: "audio") ? row.text(words) : "", place: row.place))
            case .media:
                media[number] = Media(identifier: row.text(identifier).uppercased(), fileName: row.text(fileName),
                                      generations: generations.map { row.text($0) }.filter { !$0.isEmpty })
            case .other: break
            }
        }
        self.note(scan.damage, in: "the table of notes, folders and files")
        notes.sort { $0.key < $1.key }
        attachments.sort { $0.key < $1.key }
    }

    /// Finds where each note's text is, without reading it.
    private mutating func readTextPlaces() async {
        guard let texts else {
            problems.append("NoteStore.sqlite holds no table of the notes' texts (ZICNOTEDATA).")
            return
        }
        var columns = NamedColumns(texts)
        let note = columns.add("ZNOTE")
        var places: [Int64: SQLiteRowPlace] = [:]
        var scan = SQLiteTableScan(file: file, table: texts, columns: columns.wanted)
        while let row = await scan.next() {
            if let key = row.integer(note) { places[key] = row.place }
        }
        self.note(scan.damage, in: "the table of the notes' texts")
        for index in notes.indices { notes[index].textPlace = places[notes[index].key] }
    }

    /// The table that says which folder a note is in, in the versions of Notes before a note named its folder itself: its
    /// name is `Z_`, the number of an entity and `NOTES`, its two columns end in `FOLDERS` and `NOTES`.
    private func folderOfNotesTable(_ tables: [SQLiteTable]) -> (table: SQLiteTable, folder: Int, note: Int)? {
        guard notes.contains(where: { $0.folder == nil }) else { return nil }
        for table in tables where table.name.uppercased().hasPrefix("Z_") && table.name.uppercased().hasSuffix("NOTES") {
            if let folder = table.columns.firstIndex(where: { $0.hasSuffix("FOLDERS") }), let note = table.columns.firstIndex(where: { $0.hasSuffix("NOTES") }) {
                return (table, folder, note)
            }
        }
        return nil
    }

    private mutating func readFolders(_ joined: (table: SQLiteTable, folder: Int, note: Int)) async {
        var folderOfNote: [Int64: Int64] = [:]
        var scan = SQLiteTableScan(file: file, table: joined.table, columns: [joined.folder, joined.note])
        while let row = await scan.next() {
            guard case .integer(let folder) = row.values[0], case .integer(let note) = row.values[1] else { continue }
            // A note is in one folder. Should it be in Recently Deleted too, it is deleted.
            if folderOfNote[note] == nil || folders[folder]?.isRecentlyDeleted == true { folderOfNote[note] = folder }
        }
        note(scan.damage, in: "the table of the folders' notes")
        for index in notes.indices where notes[index].folder == nil { notes[index].folder = folderOfNote[notes[index].key] }
    }

    // MARK: One text or table

    /// The most bytes the text of a note, or a table, may take once decompressed.
    private static let maximumTextSize = 32 * 1_048_576

    /// The message that holds the text of `note`, decompressed. `nil` when the database holds none.
    func text(of note: Note) async throws -> ProtobufMessage? {
        guard let texts, let place = note.textPlace else { return nil }
        var columns = NamedColumns(texts)
        let data = columns.add("ZDATA", isNumbered: false)
        let values = try await file.values(of: columns.wanted, at: place, in: texts)
        guard let bytes = SQLiteRow(place: place, values: values).blob(data) else { return nil }
        return ProtobufMessage(try GzipDecoder.decode(bytes, maximumSize: AppleNotesLibrary.maximumTextSize))
    }

    /// The message that holds the content of `attachment`, a table's cells or a gallery's list. `nil` when there is none.
    func content(of attachment: Attachment) async throws -> ProtobufMessage? {
        var columns = NamedColumns(objects)
        let data = columns.add("ZMERGEABLEDATA")
        let values = try await file.values(of: columns.wanted, at: attachment.place, in: objects)
        guard let bytes = SQLiteRow(place: attachment.place, values: values).blob(data) else { return nil }
        return ProtobufMessage(GzipDecoder.isGzip(bytes) ? try GzipDecoder.decode(bytes, maximumSize: AppleNotesLibrary.maximumTextSize) : bytes)
    }
}

/// The columns of a table asked for by name.
///
/// Core Data gives entities that share a table a column each for attributes of one name, telling them apart by a number
/// (`ZTITLE`, `ZTITLE1`, `ZTITLE2`), and which entity has which number changes with the model. A row fills the column of
/// its own entity alone, so an attribute is the first of the numbered columns that holds anything.
private struct NamedColumns {
    /// Where in a row's values an attribute may be.
    typealias Attribute = Range<Int>

    private let table: SQLiteTable
    /// The columns to read, for a scan.
    private(set) var wanted: [Int] = []

    init(_ table: SQLiteTable) {
        self.table = table
    }

    /// Asks for the attribute `name`, with its numbered columns unless `isNumbered` is false.
    mutating func add(_ name: String, isNumbered: Bool = true) -> Attribute {
        let start = wanted.count
        for (index, column) in table.columns.enumerated() where column.hasPrefix(name) {
            let rest = column.dropFirst(name.count)
            if rest.isEmpty || isNumbered && rest.allSatisfy({ $0.isASCII && $0.isNumber }) { wanted.append(index) }
        }
        return start..<wanted.count
    }
}

extension SQLiteRow {
    fileprivate func integer(_ attribute: NamedColumns.Attribute) -> Int64? {
        for value in values[attribute] {
            if case .integer(let number) = value { return number }
        }
        return nil
    }

    fileprivate func isTrue(_ attribute: NamedColumns.Attribute) -> Bool {
        values[attribute].contains(.integer(1))
    }

    /// The text, empty when there is none.
    fileprivate func text(_ attribute: NamedColumns.Attribute) -> String {
        for value in values[attribute] {
            if case .text(let text) = value, !text.isEmpty { return text }
        }
        return ""
    }

    fileprivate func blob(_ attribute: NamedColumns.Attribute) -> [UInt8]? {
        for value in values[attribute] {
            if case .blob(let bytes) = value, !bytes.isEmpty { return bytes }
        }
        return nil
    }

    /// A moment, as seconds since 1970. Core Data counts them from the start of 2001.
    fileprivate func moment(_ attribute: NamedColumns.Attribute) -> Int64? {
        for value in values[attribute] {
            let seconds: Double
            switch value {
            case .real(let number): seconds = number
            case .integer(let number): seconds = Double(number)
            default: continue
            }
            if seconds != 0, seconds > -1e11, seconds < 1e11 { return Int64(seconds.rounded(.down)) + 978_307_200 }
        }
        return nil
    }
}
