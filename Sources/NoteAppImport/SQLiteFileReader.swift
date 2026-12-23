/**
 * File: SQLiteFileReader.swift
 * ----------------------------
 * Layer: Note apps
 * Description: Reads the tables of an SQLite database file, with the committed changes still in its write-ahead log,
 *              from bytes read by range: never written to, never locked, every size and offset in it checked.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore

/// A value of a database's row.
enum SQLiteValue: Equatable, Sendable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob([UInt8])
}

/// Why a database, or a part of one, cannot be read.
struct SQLiteFileError: Error, Equatable, Sendable {
    /// What is wrong, in words.
    let reason: String

    init(_ reason: String) {
        self.reason = reason
    }
}

/// A table of a database: where it starts, and its columns.
struct SQLiteTable: Sendable, Equatable {
    var name: String
    var rootPage: UInt32
    /// The columns' names in capitals, in the order a row holds their values.
    var columns: [String]
    /// The column declared `INTEGER PRIMARY KEY`, whose value is the row's own number.
    var rowNumberColumn: Int?
}

/// Where a row lies: a cell of a page.
struct SQLiteRowPlace: Sendable, Equatable {
    var page: UInt32
    var cell: Int
}

/// A row, with the values of the columns asked for, in the order they were asked for.
struct SQLiteRow: Sendable {
    var place: SQLiteRowPlace
    var values: [SQLiteValue]
}

/// An SQLite database read from its file and its write-ahead log, after the file format sqlite.org describes.
///
/// It reads whole tables, row by row, and a row again at its place. It has no query, no index and no lock. A database
/// another app has open is read as its last committed change left it, as long as that app does not change it meanwhile,
/// which a `Fingerprint` taken before and one taken after tell.
struct SQLiteFile: Sendable {
    private let source: any RandomAccessSource
    private let log: SQLiteWriteAheadLog?
    private let pageSize: Int
    /// The bytes of a page that hold content: some databases reserve a few at each page's end.
    private let usableSize: Int
    private let pageCount: UInt32
    private let textEncoding: UInt32
    /// Why the write-ahead log given was not read, `nil` when it was or when there is none.
    let unreadLogReason: String?

    /// The most bytes the rows of one table can hold: every byte of a sound database belongs to one row alone.
    fileprivate var byteCount: UInt64 {
        source.size + (log?.source.size ?? 0)
    }

    private static let magic = Array("SQLite format 3\u{0}".utf8)
    private static let headerSize = 100

    /// The database in `source`, with the committed changes of `logSource`, the file named like it with `-wal` after it.
    static func open(_ source: any RandomAccessSource, writeAheadLog logSource: (any RandomAccessSource)?) async throws -> SQLiteFile {
        var log: SQLiteWriteAheadLog?
        var unreadLogReason: String?
        if let logSource, logSource.size > 0 {
            do {
                log = try await SQLiteWriteAheadLog.read(logSource)
            } catch let error as SQLiteFileError {
                unreadLogReason = error.reason
            }
        }
        // The first page of the file is older than the one the log may hold.
        var header: [UInt8] = []
        if let log, let offset = log.pageOffsets[1] {
            header = try await readExactly(from: log.source, at: offset, count: headerSize)
        } else if source.size >= UInt64(headerSize) {
            header = try await readExactly(from: source, at: 0, count: headerSize)
        }
        guard header.starts(with: magic) else { throw SQLiteFileError("it is no SQLite database") }
        let written = Int(BigEndian.uint16(header, at: 16))
        let pageSize = written == 1 ? 65_536 : written
        guard (512...65_536).contains(pageSize), pageSize & (pageSize - 1) == 0 else { throw SQLiteFileError("its page size is damaged") }
        guard header[19] <= 2 else { throw SQLiteFileError("it is of a later form of SQLite") }
        let usableSize = pageSize - Int(header[20])
        guard usableSize >= 480 else { throw SQLiteFileError("its page size is damaged") }
        if let read = log, read.pageSize != pageSize {
            unreadLogReason = "its pages are of another size than the database's"
            log = nil
        }
        let filePageCount = UInt32(clamping: (source.size + UInt64(pageSize) - 1) / UInt64(pageSize))
        return SQLiteFile(source: source, log: log, pageSize: pageSize, usableSize: usableSize, pageCount: log?.pageCount ?? filePageCount,
                          textEncoding: BigEndian.uint32(header, at: 56), unreadLogReason: unreadLogReason)
    }

    private init(source: any RandomAccessSource, log: SQLiteWriteAheadLog?, pageSize: Int, usableSize: Int, pageCount: UInt32,
                 textEncoding: UInt32, unreadLogReason: String?) {
        self.source = source
        self.log = log
        self.pageSize = pageSize
        self.usableSize = usableSize
        self.pageCount = pageCount
        self.textEncoding = textEncoding
        self.unreadLogReason = unreadLogReason
    }

    // MARK: Changes meanwhile

    /// The database's sizes and headers, which another app's writes change: a checkpoint the file's header, a change the
    /// log's size, or its header when the log starts anew.
    struct Fingerprint: Equatable, Sendable {
        var sizes: [UInt64]
        var headers: [[UInt8]]
    }

    /// The fingerprint of the database in `source` and its log.
    static func fingerprint(of source: any RandomAccessSource, writeAheadLog logSource: (any RandomAccessSource)?) async throws -> Fingerprint {
        var fingerprint = Fingerprint(sizes: [source.size], headers: [try await source.read(at: 0, count: headerSize)])
        if let logSource {
            fingerprint.sizes.append(logSource.size)
            fingerprint.headers.append(try await logSource.read(at: 0, count: SQLiteWriteAheadLog.headerSize))
        }
        return fingerprint
    }

    // MARK: Tables

    /// The tables of the database, and how many parts of their list are damaged.
    func tables() async throws -> (tables: [SQLiteTable], damage: SQLiteDamage) {
        // The list of tables is itself a table, on the first page: type, name, tbl_name, rootpage, sql.
        let list = SQLiteTable(name: "sqlite_schema", rootPage: 1, columns: ["TYPE", "NAME", "TBL_NAME", "ROOTPAGE", "SQL"], rowNumberColumn: nil)
        var scan = SQLiteTableScan(file: self, table: list, columns: [0, 1, 3, 4])
        var tables: [SQLiteTable] = []
        while let row = await scan.next() {
            guard row.values[0] == .text("table"), case .text(let name) = row.values[1], case .integer(let root) = row.values[2],
                case .text(let statement) = row.values[3], let rootPage = UInt32(exactly: root)
            else { continue }
            let (columns, rowNumberColumn) = SQLiteFile.columns(ofCreateStatement: statement)
            tables.append(SQLiteTable(name: name, rootPage: rootPage, columns: columns, rowNumberColumn: rowNumberColumn))
        }
        return (tables, scan.damage)
    }

    /// The names of the columns a `CREATE TABLE` statement declares, in capitals, and which of them is the row's number.
    static func columns(ofCreateStatement statement: String) -> (names: [String], rowNumberColumn: Int?) {
        let bytes = Array(statement.utf8)
        guard let open = bytes.firstIndex(of: UInt8(ascii: "(")) else { return ([], nil) }
        var definitions: [[UInt8]] = [[]]
        var depth = 0
        var closingQuote: UInt8?
        scanning: for byte in bytes[(open + 1)...] {
            if let quote = closingQuote {
                if byte == quote { closingQuote = nil }
            } else {
                switch byte {
                case UInt8(ascii: "\""), UInt8(ascii: "'"), UInt8(ascii: "`"): closingQuote = byte
                case UInt8(ascii: "["): closingQuote = UInt8(ascii: "]")
                case UInt8(ascii: "("): depth += 1
                case UInt8(ascii: ")"):
                    if depth == 0 { break scanning }
                    depth -= 1
                case UInt8(ascii: ",") where depth == 0:
                    definitions.append([])
                    continue scanning
                default: break
                }
            }
            definitions[definitions.count - 1].append(byte)
        }
        var names: [String] = []
        var rowNumberColumn: Int?
        for definition in definitions {
            let text = String(decoding: definition, as: UTF8.self).trimmingSpacesAndLineBreaks()
            guard let first = text.first else { continue }
            let name: String
            let rest: Substring
            if let closing: Character = ["\"": "\"", "'": "'", "`": "`", "[": "]"][first] {
                let inside = text.dropFirst()
                let end = inside.firstIndex(of: closing) ?? inside.endIndex
                name = String(inside[..<end])
                rest = inside[end...].dropFirst()
            } else {
                let end = text.firstIndex(where: { $0.isWhitespace || $0 == "(" }) ?? text.endIndex
                name = String(text[..<end])
                rest = text[end...]
                if ["CONSTRAINT", "PRIMARY", "UNIQUE", "CHECK", "FOREIGN"].contains(name.uppercased()) { continue }
            }
            let words = rest.uppercased().split(whereSeparator: { $0.isWhitespace })
            if words.count >= 3, words[0] == "INTEGER", words[1] == "PRIMARY", words[2].hasPrefix("KEY") { rowNumberColumn = names.count }
            names.append(name.uppercased())
        }
        return (names, rowNumberColumn)
    }

    // MARK: Pages

    /// The bytes of the page `number`, from the log when it holds a later one than the file.
    fileprivate func page(_ number: UInt32) async throws -> SQLitePage {
        SQLitePage(number: number, bytes: try await pageBytes(number))
    }

    private func pageBytes(_ number: UInt32) async throws -> [UInt8] {
        guard number >= 1, number <= pageCount else { throw SQLiteFileError("it names a page it does not have") }
        if let log, let offset = log.pageOffsets[number] { return try await readExactly(from: log.source, at: offset, count: pageSize) }
        return try await readExactly(from: source, at: UInt64(number - 1) * UInt64(pageSize), count: pageSize)
    }

    // MARK: Rows

    /// The values of `columns` in the row at `place` of `table`.
    func values(of columns: [Int], at place: SQLiteRowPlace, in table: SQLiteTable) async throws -> [SQLiteValue] {
        var budget = byteCount
        return try await values(of: columns, inCell: place.cell, of: try await page(place.page), table: table, budget: &budget)
    }

    /// The values of `columns` in the row of the cell `cell`. No more of the row is read than reaches the last of them, and
    /// `budget` is what the row may still take.
    fileprivate func values(of columns: [Int], inCell cell: Int, of page: SQLitePage, table: SQLiteTable, budget: inout UInt64) async throws -> [SQLiteValue] {
        guard page.kind == .tableLeaf, let start = page.cellStart(cell) else { throw SQLiteFileError("a row is not where it should be") }
        var position = start
        guard let declaredSize = SQLiteFile.varint(page.bytes, at: &position), let rowNumber = SQLiteFile.varint(page.bytes, at: &position) else {
            throw SQLiteFileError("a row is cut short")
        }
        guard declaredSize <= budget else { throw SQLiteFileError("a row claims more bytes than the database has") }
        let size = Int(declaredSize)
        // How much of a row a page holds itself: the format's rule for the leaf of a table.
        let largestLocal = usableSize - 35
        var localSize = size
        if size > largestLocal {
            let smallest = (usableSize - 12) * 32 / 255 - 23
            let fitting = smallest + (size - smallest) % (usableSize - 4)
            localSize = fitting <= largestLocal ? fitting : smallest
        }
        let isSpilled = localSize < size
        guard position + localSize + (isSpilled ? 4 : 0) <= usableSize else { throw SQLiteFileError("a row is cut short") }
        var payload = Array(page.bytes[position..<(position + localSize)])
        budget -= UInt64(localSize)
        var nextPage = isSpilled ? BigEndian.uint32(page.bytes, at: position + localSize) : 0

        /// Reads on along the row's further pages until `payload` holds `count` bytes.
        func extend(to count: Int) async throws {
            guard count <= size else { throw SQLiteFileError("a row's values reach past its end") }
            while payload.count < count {
                guard nextPage != 0 else { throw SQLiteFileError("a row is cut short") }
                let bytes = try await pageBytes(nextPage)
                nextPage = BigEndian.uint32(bytes, at: 0)
                let taken = min(usableSize - 4, size - payload.count)
                guard UInt64(taken) <= budget else { throw SQLiteFileError("its rows claim more bytes than the database has") }
                budget -= UInt64(taken)
                payload.append(contentsOf: bytes[4..<(4 + taken)])
            }
        }

        // The record's header: its own size, then the type of each value.
        position = 0
        guard let declaredHeaderSize = SQLiteFile.varint(payload, at: &position), declaredHeaderSize <= declaredSize else {
            throw SQLiteFileError("a row's header is damaged")
        }
        let headerSize = Int(declaredHeaderSize)
        try await extend(to: headerSize)
        let lastColumn = columns.max() ?? -1
        var places: [(type: UInt64, start: Int, count: Int)] = []
        var valueStart = headerSize
        while position < headerSize, places.count <= lastColumn {
            guard let type = SQLiteFile.varint(payload, at: &position), let count = SQLiteFile.byteCount(ofType: type, atMost: size - valueStart) else {
                throw SQLiteFileError("a row's values reach past its end")
            }
            places.append((type, valueStart, count))
            valueStart += count
        }
        // The last value asked for that holds anything says how far to read.
        var needed = headerSize
        for column in columns where column < places.count && places[column].count > 0 { needed = max(needed, places[column].start + places[column].count) }
        try await extend(to: needed)
        return columns.map { column in
            if column == table.rowNumberColumn { return .integer(Int64(bitPattern: rowNumber)) }
            // A row written before a column was added to the table ends before it.
            guard column >= 0, column < places.count else { return .null }
            let place = places[column]
            return value(ofType: place.type, bytes: payload[place.start..<(place.start + place.count)])
        }
    }

    private static func byteCount(ofType type: UInt64, atMost limit: Int) -> Int? {
        let count: UInt64
        switch type {
        case 0, 8, 9: count = 0
        case 1...4: count = type
        case 5: count = 6
        case 6, 7: count = 8
        case 10, 11: return nil
        default: count = (type - 12) / 2
        }
        return limit >= 0 && count <= UInt64(limit) ? Int(count) : nil
    }

    private func value(ofType type: UInt64, bytes: ArraySlice<UInt8>) -> SQLiteValue {
        switch type {
        case 0: return .null
        case 8: return .integer(0)
        case 9: return .integer(1)
        case 1...6:
            var number: UInt64 = bytes.first.map { $0 >= 0x80 } ?? false ? .max : 0
            for byte in bytes { number = number << 8 | UInt64(byte) }
            return .integer(Int64(bitPattern: number))
        case 7:
            var pattern: UInt64 = 0
            for byte in bytes { pattern = pattern << 8 | UInt64(byte) }
            let number = Double(bitPattern: pattern)
            return number.isNaN ? .null : .real(number)
        default:
            return type % 2 == 0 ? .blob(Array(bytes)) : .text(text(of: bytes))
        }
    }

    private func text(of bytes: ArraySlice<UInt8>) -> String {
        guard textEncoding == 2 || textEncoding == 3 else { return String(decoding: bytes, as: UTF8.self) }
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count / 2)
        var position = bytes.startIndex
        while position + 1 < bytes.endIndex {
            let first = UInt16(bytes[position]), second = UInt16(bytes[position + 1])
            units.append(textEncoding == 2 ? second << 8 | first : first << 8 | second)
            position += 2
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// The number of up to nine bytes at `position`, which moves past it: seven bits a byte, the highest first, eight in the
    /// ninth. `nil` when the bytes end inside it.
    fileprivate static func varint(_ bytes: [UInt8], at position: inout Int) -> UInt64? {
        var value: UInt64 = 0
        for index in 0..<9 {
            guard position >= 0, position < bytes.count else { return nil }
            let byte = bytes[position]
            position += 1
            if index == 8 { return value << 8 | UInt64(byte) }
            value = value << 7 | UInt64(byte & 0x7F)
            if byte & 0x80 == 0 { return value }
        }
        return value
    }
}

/// What of a table could not be read.
struct SQLiteDamage: Sendable, Equatable {
    /// The rows and pages passed over.
    var count = 0
    /// What was wrong with the first of them.
    var reason = ""

    mutating func add(_ error: any Error) {
        if count == 0 { reason = (error as? SQLiteFileError)?.reason ?? ImportReport.text(describing: error) }
        count += 1
    }
}

/// The rows of a table one after the other.
///
/// The pages of the table's tree still to visit are kept in a list, no page visited twice, so that a tree whose pages lead
/// back to themselves ends. A damaged row or page is passed over and counted.
struct SQLiteTableScan {
    private let file: SQLiteFile
    private let table: SQLiteTable
    private let columns: [Int]
    private var pendingPages: [UInt32]
    private var seenPages: Set<UInt32>
    private var leaf: SQLitePage?
    private var nextCell = 0
    /// The bytes the rest of the rows may hold together.
    private var budget: UInt64
    private(set) var damage = SQLiteDamage()

    /// The rows of `table`, with the values of `columns` (places in `table.columns`).
    init(file: SQLiteFile, table: SQLiteTable, columns: [Int]) {
        self.file = file
        self.table = table
        self.columns = columns
        pendingPages = [table.rootPage]
        seenPages = [table.rootPage]
        budget = file.byteCount
    }

    /// The next row that can be read, `nil` after the last.
    mutating func next() async -> SQLiteRow? {
        while true {
            if let page = leaf {
                while nextCell < page.cellCount {
                    let cell = nextCell
                    nextCell += 1
                    do {
                        let values = try await file.values(of: columns, inCell: cell, of: page, table: table, budget: &budget)
                        return SQLiteRow(place: SQLiteRowPlace(page: page.number, cell: cell), values: values)
                    } catch {
                        damage.add(error)
                    }
                }
                leaf = nil
            }
            guard let number = pendingPages.popLast() else { return nil }
            do {
                try visit(try await file.page(number))
            } catch {
                damage.add(error)
            }
        }
    }

    private mutating func visit(_ page: SQLitePage) throws {
        switch page.kind {
        case .tableLeaf:
            leaf = page
            nextCell = 0
        case .tableInterior:
            var children: [UInt32] = []
            for cell in 0..<page.cellCount {
                guard let start = page.cellStart(cell), start + 4 <= page.bytes.count else {
                    damage.add(SQLiteFileError("a page's list of pages is damaged"))
                    continue
                }
                children.append(BigEndian.uint32(page.bytes, at: start))
            }
            children.append(page.lastChild)
            for child in children.reversed() {
                if seenPages.insert(child).inserted {
                    pendingPages.append(child)
                } else {
                    damage.add(SQLiteFileError("a page is named twice"))
                }
            }
        case nil: throw SQLiteFileError("a page is no part of a table")
        }
    }
}

/// A page of a table's tree.
private struct SQLitePage: Sendable {
    enum Kind: Sendable {
        case tableInterior, tableLeaf
    }

    let number: UInt32
    let bytes: [UInt8]
    /// The first page starts with the database's own header.
    private var headerStart: Int {
        number == 1 ? 100 : 0
    }

    init(number: UInt32, bytes: [UInt8]) {
        self.number = number
        self.bytes = bytes
    }

    var kind: Kind? {
        switch bytes[headerStart] {
        case 5: return .tableInterior
        case 13: return .tableLeaf
        default: return nil
        }
    }

    private var cellListStart: Int {
        headerStart + (bytes[headerStart] == 5 ? 12 : 8)
    }

    /// The number of cells, at most as many as their list has room for.
    var cellCount: Int {
        min(Int(BigEndian.uint16(bytes, at: headerStart + 3)), (bytes.count - cellListStart) / 2)
    }

    /// Where the cell `index` starts, `nil` for one outside the page.
    func cellStart(_ index: Int) -> Int? {
        guard index >= 0, index < cellCount else { return nil }
        let start = Int(BigEndian.uint16(bytes, at: cellListStart + 2 * index))
        return start >= cellListStart && start < bytes.count ? start : nil
    }

    /// The page after the last cell's, of a page that lists pages.
    var lastChild: UInt32 {
        BigEndian.uint32(bytes, at: headerStart + 8)
    }
}

/// The pages a write-ahead log holds later forms of than the database file.
private struct SQLiteWriteAheadLog: Sendable {
    let source: any RandomAccessSource
    let pageSize: Int
    /// Where the last committed form of each page starts in the log.
    let pageOffsets: [UInt32: UInt64]
    /// The database's pages after the last committed change.
    let pageCount: UInt32

    static let headerSize = 32
    private static let frameHeaderSize = 24

    /// The log in `source` up to its last committed change, `nil` when it holds none: the frames that carry the log's own
    /// salt and whose checksum, which runs on from frame to frame, is right.
    static func read(_ source: any RandomAccessSource) async throws -> SQLiteWriteAheadLog? {
        guard source.size >= UInt64(headerSize) else { return nil }
        let header = try await readExactly(from: source, at: 0, count: headerSize)
        let magic = BigEndian.uint32(header, at: 0)
        guard magic == 0x377F_0682 || magic == 0x377F_0683 else { throw SQLiteFileError("it is no write-ahead log of SQLite") }
        let pageSize = Int(clamping: BigEndian.uint32(header, at: 8))
        guard (512...65_536).contains(pageSize), pageSize & (pageSize - 1) == 0 else { throw SQLiteFileError("its page size is damaged") }
        var checksum = Checksum(isBigEndian: magic == 0x377F_0683)
        checksum.add(header[0..<24])
        guard checksum.first == BigEndian.uint32(header, at: 24), checksum.second == BigEndian.uint32(header, at: 28) else {
            throw SQLiteFileError("its header is damaged")
        }
        var committed: [UInt32: UInt64] = [:]
        var pending: [(page: UInt32, offset: UInt64)] = []
        var pageCount: UInt32 = 0
        var offset = UInt64(headerSize)
        let frameSize = frameHeaderSize + pageSize
        while source.size - offset >= UInt64(frameSize) {
            let frame = try await readExactly(from: source, at: offset, count: frameSize)
            guard frame[8..<16] == header[16..<24] else { break }
            checksum.add(frame[0..<8])
            checksum.add(frame[frameHeaderSize...])
            guard checksum.first == BigEndian.uint32(frame, at: 16), checksum.second == BigEndian.uint32(frame, at: 20) else { break }
            pending.append((BigEndian.uint32(frame, at: 0), offset + UInt64(frameHeaderSize)))
            let pagesAfterCommit = BigEndian.uint32(frame, at: 4)
            if pagesAfterCommit > 0 {
                for (page, place) in pending { committed[page] = place }
                pending = []
                pageCount = pagesAfterCommit
            }
            offset += UInt64(frameSize)
        }
        return pageCount == 0 ? nil : SQLiteWriteAheadLog(source: source, pageSize: pageSize, pageOffsets: committed, pageCount: pageCount)
    }

    /// The log's running checksum over pairs of 32-bit numbers.
    private struct Checksum {
        let isBigEndian: Bool
        var first: UInt32 = 0
        var second: UInt32 = 0

        init(isBigEndian: Bool) {
            self.isBigEndian = isBigEndian
        }

        mutating func add(_ bytes: ArraySlice<UInt8>) {
            var position = bytes.startIndex
            while position + 8 <= bytes.endIndex {
                first = first &+ number(bytes, at: position) &+ second
                second = second &+ number(bytes, at: position + 4) &+ first
                position += 8
            }
        }

        private func number(_ bytes: ArraySlice<UInt8>, at position: Int) -> UInt32 {
            let number = UInt32(bytes[position]) << 24 | UInt32(bytes[position + 1]) << 16 | UInt32(bytes[position + 2]) << 8 | UInt32(bytes[position + 3])
            return isBigEndian ? number : number.byteSwapped
        }
    }
}

/// Numbers written with their highest byte first. Past the end of the bytes they are 0.
private enum BigEndian {
    static func uint16(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= bytes.count else { return 0 }
        return UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
    }

    static func uint32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(uint16(bytes, at: offset)) << 16 | UInt32(uint16(bytes, at: offset + 2))
    }
}
