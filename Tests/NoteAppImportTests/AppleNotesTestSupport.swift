/**
 * File: AppleNotesTestSupport.swift
 * ---------------------------------
 * Layer: Tests
 * Description: Writes made-up libraries of Apple's Notes for the tests: the database's rows, the messages of notes,
 *              tables and galleries, and the files beside the database. No byte of it comes from a real library.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore
@testable import NoteAppImport

/// The fields of a Protocol Buffers message.
enum Message {
    static func varint(_ number: Int) -> [UInt8] {
        var bytes: [UInt8] = []
        var rest = UInt64(bitPattern: Int64(number))
        repeat {
            bytes.append(UInt8(rest & 0x7F) | (rest > 0x7F ? 0x80 : 0))
            rest >>= 7
        } while rest > 0
        return bytes
    }

    static func number(_ field: Int, _ number: Int) -> [UInt8] {
        varint(field << 3) + varint(number)
    }

    static func bytes(_ field: Int, _ bytes: [UInt8]) -> [UInt8] {
        varint(field << 3 | 2) + varint(bytes.count) + bytes
    }

    static func text(_ field: Int, _ text: String) -> [UInt8] {
        bytes(field, Array(text.utf8))
    }

    static func float(_ field: Int, _ number: Float) -> [UInt8] {
        varint(field << 3 | 5) + (0..<4).map { UInt8(truncatingIfNeeded: number.bitPattern >> (8 * $0)) }
    }
}

/// `bytes` in a gzip file, stored without compression.
func gzip(_ bytes: [UInt8]) -> [UInt8] {
    var result: [UInt8] = [0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 0x13]
    var start = 0
    repeat {
        let end = min(start + 65_535, bytes.count)
        let count = end - start
        result += [end == bytes.count ? 1 : 0, UInt8(count & 0xFF), UInt8(count >> 8), UInt8(~count & 0xFF), UInt8(~count >> 8 & 0xFF)] + bytes[start..<end]
        start = end
    } while start < bytes.count
    let checksum = CRC32.checksum(of: bytes)
    for number in [checksum, UInt32(bytes.count)] { result += (0..<4).map { UInt8(truncatingIfNeeded: number >> (8 * $0)) } }
    return result
}

/// A text of Notes made run by run.
struct NoteText {
    private var text = ""
    private var runs: [UInt8] = []

    /// A paragraph's style: its kind, `nil` for body text, and more fields.
    static func paragraph(_ kind: Int?, indent: Int = 0, isDone: Bool? = nil, _ more: [UInt8] = []) -> [UInt8] {
        var fields = kind.map { Message.number(1, $0) } ?? []
        if indent > 0 { fields += Message.number(4, indent) }
        if let isDone { fields += Message.bytes(5, Message.bytes(1, [1, 2, 3]) + Message.number(2, isDone ? 1 : 0)) }
        return Message.bytes(2, fields + more)
    }

    /// Adds `run` with its paragraph's style and its own fields.
    func adding(_ run: String, _ paragraph: [UInt8] = [], _ style: [UInt8] = []) -> NoteText {
        var next = self
        next.text += run
        next.runs += Message.bytes(5, Message.number(1, run.utf16.count) + paragraph + style)
        return next
    }

    func adding(attachment identifier: String, type: String, _ paragraph: [UInt8] = []) -> NoteText {
        adding("\u{FFFC}", paragraph, Message.bytes(12, Message.text(1, identifier) + Message.text(2, type)))
    }

    /// The message of the text alone, as a table's cell holds it.
    var message: [UInt8] {
        Message.text(2, text) + runs
    }

    /// The message a note's row holds.
    var document: [UInt8] {
        Message.number(1, 0) + Message.bytes(2, Message.number(1, 0) + Message.number(2, 0) + Message.bytes(3, message))
    }
}

/// The objects by which Notes merges tables and galleries.
struct MergeableObjectsBuilder {
    private(set) var objects: [[UInt8]] = []
    private var identifiers: [[UInt8]] = []
    private static let partNames = ["self", "crRows", "crColumns", "cellColumns", "crTableColumnDirection", "UUIDIndex"]
    private static let kinds = ["com.apple.notes.CRTable", "com.apple.notes.ICTable", "com.apple.CRDT.NSUUID", "com.apple.CRDT.NSString"]

    mutating func add(_ object: [UInt8]) -> Int {
        objects.append(object)
        return objects.count - 1
    }

    static func reference(_ object: Int) -> [UInt8] {
        Message.number(6, object)
    }

    mutating func addMap(kind: Int, _ parts: [(name: Int, value: [UInt8])]) -> Int {
        add(Message.bytes(13, Message.number(1, kind) + parts.flatMap { Message.bytes(3, Message.number(1, $0.name) + Message.bytes(2, $0.value)) }))
    }

    mutating func addIdentifier(_ identifier: [UInt8]) -> Int {
        identifiers.append(identifier)
        return addMap(kind: 2, [(5, Message.number(2, identifiers.count - 1))])
    }

    static func pairs(_ pairs: [(Int, Int)]) -> [UInt8] {
        pairs.flatMap { Message.bytes(1, Message.bytes(1, reference($0.0)) + Message.bytes(2, reference($0.1))) }
    }

    /// The set of the rows, or columns, `order`, by numbers that stand for them. Those in `removed` were taken out.
    mutating func addOrderedSet(_ order: [UInt8], removed: Set<UInt8> = []) -> (object: Int, identifiers: [UInt8: Int]) {
        var contents: [(Int, Int)] = []
        var elements: [(Int, Int)] = []
        var array: [UInt8] = []
        var objectOfNumber: [UInt8: Int] = [:]
        for number in order {
            let place = [UInt8](repeating: number, count: 15) + [1], item = [UInt8](repeating: number, count: 15) + [2]
            let placeObject = addIdentifier(place), itemObject = addIdentifier(item)
            array += Message.bytes(2, Message.number(1, 0) + Message.bytes(2, place))
            contents.append((placeObject, itemObject))
            if !removed.contains(number) { elements.append((placeObject, placeObject)) }
            objectOfNumber[number] = itemObject
        }
        let ordering = Message.bytes(1, array) + Message.bytes(2, MergeableObjectsBuilder.pairs(contents))
        return (add(Message.bytes(16, Message.bytes(1, ordering) + Message.bytes(2, MergeableObjectsBuilder.pairs(elements)))), objectOfNumber)
    }

    var message: [UInt8] {
        let data = objects.flatMap { Message.bytes(3, $0) } + MergeableObjectsBuilder.partNames.flatMap { Message.text(4, $0) }
            + MergeableObjectsBuilder.kinds.flatMap { Message.text(5, $0) } + identifiers.flatMap { Message.bytes(6, $0) }
        return Message.bytes(2, Message.bytes(3, data))
    }

    /// The message of a table: its `rows`, whose places are given apart from the order they are written in.
    static func table(_ cells: [(row: UInt8, column: UInt8, text: NoteText)], rows: [UInt8], columns: [UInt8], removed: Set<UInt8> = [], direction: String? = nil) -> [UInt8] {
        var builder = MergeableObjectsBuilder()
        let (rowSet, rowObjects) = builder.addOrderedSet(rows, removed: removed)
        let (columnSet, columnObjects) = builder.addOrderedSet(columns)
        var columnPairs: [(Int, Int)] = []
        for (column, columnObject) in columnObjects.sorted(by: { $0.key < $1.key }) {
            var rowPairs: [(Int, Int)] = []
            for cell in cells where cell.column == column {
                if let row = rowObjects[cell.row] { rowPairs.append((row, builder.add(Message.bytes(10, cell.text.message)))) }
            }
            columnPairs.append((columnObject, builder.add(Message.bytes(6, pairs(rowPairs)))))
        }
        let cellColumns = builder.add(Message.bytes(6, pairs(columnPairs)))
        var parts = [(1, reference(rowSet)), (2, reference(columnSet)), (3, reference(cellColumns))]
        if let direction { parts.append((4, reference(builder.addMap(kind: 3, [(0, Message.text(4, direction))])))) }
        _ = builder.addMap(kind: 1, parts.map { (name: $0.0, value: $0.1) })
        return builder.message
    }

    /// The message of a gallery that lists `attachments`.
    static func gallery(_ attachments: [String]) -> [UInt8] {
        var builder = MergeableObjectsBuilder()
        let objects = attachments.map { identifier in builder.addMap(kind: 3, [(0, Message.text(4, identifier))]) }
        _ = builder.add(Message.bytes(5, objects.flatMap { Message.bytes(1, Message.bytes(2, reference($0))) }))
        return builder.message
    }
}

/// A made-up library.
struct NotesLibraryBuilder {
    enum Entity: Int64 {
        case attachment = 5, inlineAttachment = 9, media = 11, note = 12, account = 14, folder = 15, hashtag = 8
    }

    /// The columns of recent versions of Notes, those a test needs.
    static let columns = ["Z_PK", "Z_ENT", "Z_OPT", "ZMARKEDFORDELETION", "ZISPASSWORDPROTECTED", "ZISPINNED", "ZFOLDERTYPE", "ZNOTE", "ZNOTE1", "ZMEDIA", "ZPARENTATTACHMENT",
                          "ZFOLDER", "ZACCOUNT7", "ZOWNER", "ZPARENT", "ZNOTEDATA", "ZCREATIONDATE", "ZCREATIONDATE3", "ZMODIFICATIONDATE1", "ZIDENTIFIER", "ZTITLE", "ZTITLE1",
                          "ZTITLE2", "ZUSERTITLE", "ZNAME", "ZFILENAME", "ZURLSTRING", "ZTYPEUTI", "ZTYPEUTI1", "ZALTTEXT", "ZTOKENCONTENTIDENTIFIER",
                          "ZADDITIONALINDEXABLETEXT", "ZGENERATION1", "ZFALLBACKIMAGEGENERATION", "ZSMARTFOLDERQUERYJSON", "ZSNIPPET", "ZMERGEABLEDATA1", "ZDURATION"]

    /// The columns of this library.
    var columns = NotesLibraryBuilder.columns
    /// The numbers of the entities, added to each: they differ between versions of Notes.
    var entityOffset: Int64 = 0
    var pageSize: Int
    private(set) var rows: [(number: Int64, values: [SQLiteValue])] = []
    private var texts: [(number: Int64, values: [SQLiteValue])] = []
    /// Tables beside those every library has.
    var moreTables: [SQLiteFileBuilder.Table] = []
    var files: [(path: String, bytes: [UInt8])] = []

    /// An empty library. Written out, as Swift before 6.4 makes none for a type with private values.
    init(pageSize: Int = 1_024) {
        self.pageSize = pageSize
    }

    /// Adds a row of `entity`, its number returned.
    @discardableResult
    mutating func add(_ entity: Entity, _ values: [String: SQLiteValue]) -> Int64 {
        let key = Int64(rows.count + 1)
        var values = values
        values["Z_ENT"] = .integer(entity.rawValue + entityOffset)
        for name in values.keys { precondition(columns.contains(name), "The made-up library has no column \(name)") }
        // The row's number is not written in its place, as SQLite does.
        rows.append((key, columns.map { values[$0] ?? .null }))
        return key
    }

    @discardableResult
    mutating func addNote(_ title: String, _ text: NoteText?, folder: Int64? = nil, identifier: String = "", _ more: [String: SQLiteValue] = [:]) -> Int64 {
        addNote(title, data: text.map { gzip($0.document) }, folder: folder, identifier: identifier, more)
    }

    @discardableResult
    mutating func addNote(_ title: String, data: [UInt8]?, folder: Int64? = nil, identifier: String = "", _ more: [String: SQLiteValue] = [:]) -> Int64 {
        var values: [String: SQLiteValue] = [columns.contains("ZTITLE1") ? "ZTITLE1" : "ZTITLE": .text(title), "ZIDENTIFIER": .text(identifier)]
        if let folder { values["ZFOLDER"] = .integer(folder) }
        let key = add(.note, values.merging(more, uniquingKeysWith: { $1 }))
        if let data { texts.append((Int64(texts.count + 1), [.null, .integer(1), .integer(key), .null, .blob(data)])) }
        return key
    }

    @discardableResult
    mutating func addAttachment(_ type: String, _ identifier: String, note: Int64, _ more: [String: SQLiteValue] = [:]) -> Int64 {
        let isInline = type.contains("inlinetextattachment")
        let values: [String: SQLiteValue] = [isInline ? "ZTYPEUTI1" : "ZTYPEUTI": .text(type), isInline ? "ZNOTE1" : "ZNOTE": .integer(note), "ZIDENTIFIER": .text(identifier)]
        return add(isInline ? .inlineAttachment : .attachment, values.merging(more, uniquingKeysWith: { $1 }))
    }

    mutating func addMedia(_ identifier: String, fileName: String, _ more: [String: SQLiteValue] = [:]) -> Int64 {
        add(.media, ["ZIDENTIFIER": .text(identifier), "ZFILENAME": .text(fileName)].merging(more, uniquingKeysWith: { $1 }))
    }

    var database: SQLiteFileBuilder {
        let entities: [(Int64, String, Int64)] = [
            (1, "ICCloudSyncingObject", 0), (4, "ICBaseAttachment", 1), (5, "ICAttachment", 4), (8, "ICHashtag", 1), (9, "ICInlineAttachment", 4), (11, "ICMedia", 1),
            (12, "ICNote", 1), (13, "ICNoteContainer", 1), (14, "ICAccount", 13), (15, "ICFolder", 13), (16, "ICNoteData", 0),
        ]
        return SQLiteFileBuilder(pageSize: pageSize, tables: [
            SQLiteFileBuilder.Table(name: "ZICCLOUDSYNCINGOBJECT", columns: columns, rows: rows),
            SQLiteFileBuilder.Table(name: "ZICNOTEDATA", columns: ["Z_PK", "Z_ENT", "ZNOTE", "ZCRYPTOTAG", "ZDATA"], rows: texts),
            SQLiteFileBuilder.Table(name: "Z_PRIMARYKEY", columns: ["Z_ENT", "Z_NAME", "Z_SUPER", "Z_MAX"], rows: entities.map { number, name, parent in
                (number, [.integer(number + entityOffset), .text(name), .integer(parent == 0 ? 0 : parent + entityOffset), .integer(1)])
            }),
        ] + moreTables)
    }

    /// The library's folder, its database whole and an empty log beside it.
    var tree: ExportFileTree {
        tree(database: database.bytes(), log: [])
    }

    func tree(database: [UInt8], log: [UInt8]?) -> ExportFileTree {
        let logFile = log.map { [(path: "NoteStore.sqlite-wal", bytes: $0)] } ?? []
        return NoteAppImportTests.tree([(path: "NoteStore.sqlite", bytes: database), (path: "NoteStore.sqlite-shm", bytes: [])] + logFile + files)
    }
}

/// An identifier as Notes writes them, made of one digit.
func madeUpIdentifier(_ digit: Character) -> String {
    [8, 4, 4, 4, 12].map { String(repeating: digit, count: $0) }.joined(separator: "-")
}
