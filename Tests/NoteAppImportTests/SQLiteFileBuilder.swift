/**
 * File: SQLiteFileBuilder.swift
 * -----------------------------
 * Layer: Tests
 * Description: Writes made-up SQLite databases and write-ahead logs as bytes, after sqlite.org's file format, for the
 *              tests of the reader: small pages, rows over several pages, trees of pages, changes left in the log.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

@testable import NoteAppImport

/// A made-up database.
struct SQLiteFileBuilder {
    struct Table {
        var name: String
        var columns: [String]
        /// The rows by their numbers, which must grow.
        var rows: [(number: Int64, values: [SQLiteValue])]
    }

    var pageSize = 1_024
    var tables: [Table] = []

    /// The bytes of the database.
    func bytes() -> [UInt8] {
        var pages: [[UInt8]] = [[]]
        var schema: [(number: Int64, values: [SQLiteValue])] = []
        for (index, table) in tables.enumerated() {
            let root = tree(of: table.rows, pages: &pages)
            let columns = table.columns.map { $0 == "Z_PK" ? "Z_PK INTEGER PRIMARY KEY" : "\($0) VARCHAR(10, 2)" }.joined(separator: ", ")
            schema.append((Int64(index + 1), [.text("table"), .text(table.name), .text(table.name), .integer(Int64(root)),
                                              .text("CREATE TABLE \(table.name) ( \(columns) , CONSTRAINT made UNIQUE (Z_PK))")]))
        }
        // The list of tables starts on the first page, after the database's header.
        let leaves = leafPages(of: schema, pages: &pages)
        pages[0] = interiorPage(leaves, headerSize: 100)
        var header = Array("SQLite format 3\u{0}".utf8)
        header += big16(pageSize == 65_536 ? 1 : pageSize)
        header += [2, 2, 0, 64, 32, 32]
        header += big32([1, pages.count, 0, 0, 1, 4, 0, 0, 1, 0, 0, 0])
        header += [UInt8](repeating: 0, count: 20)
        header += big32([1, 3_045_000])
        pages[0].replaceSubrange(0..<100, with: header)
        return pages.flatMap { $0 }
    }

    /// The write-ahead log that turns the database `old` into `new`, of the same page size: a frame for each page that
    /// differs, the last a commit. `uncommitted` pages follow without one.
    static func writeAheadLog(from old: [UInt8], to new: [UInt8], pageSize: Int, uncommitted: [(page: Int, bytes: [UInt8])] = []) -> [UInt8] {
        var log = big32([0x377F_0683, 3_007_000, pageSize, 0, 0x1234_5678, 0x0BAD_CAFE])
        var sum: (UInt32, UInt32) = (0, 0)
        func add(_ bytes: [UInt8]) {
            for start in stride(from: 0, to: bytes.count - 7, by: 8) {
                func number(_ at: Int) -> UInt32 { bytes[at..<(at + 4)].reduce(0) { $0 << 8 | UInt32($1) } }
                sum.0 = sum.0 &+ number(start) &+ sum.1
                sum.1 = sum.1 &+ number(start + 4) &+ sum.0
            }
        }
        add(log)
        log += big32([Int(sum.0), Int(sum.1)])
        let pageCount = new.count / pageSize
        let changed = (0..<pageCount).filter { page in
            let range = page * pageSize..<(page + 1) * pageSize
            return old.count < range.upperBound || old[range] != new[range]
        }
        var frames = changed.map { (page: $0 + 1, bytes: Array(new[$0 * pageSize..<($0 + 1) * pageSize]), commit: $0 == changed.last ? pageCount : 0) }
        frames += uncommitted.map { (page: $0.page, bytes: $0.bytes, commit: 0) }
        for frame in frames {
            let start = big32([frame.page, frame.commit])
            add(start)
            add(frame.bytes)
            log += start
            log += big32([0x1234_5678, 0x0BAD_CAFE, Int(sum.0), Int(sum.1)])
            log += frame.bytes
        }
        return log
    }

    // MARK: Pages

    private func tree(of rows: [(number: Int64, values: [SQLiteValue])], pages: inout [[UInt8]]) -> Int {
        var level = leafPages(of: rows, pages: &pages)
        while level.count > 1 {
            var next: [(page: Int, lastRow: Int64)] = []
            for start in stride(from: 0, to: level.count, by: 20) {
                let children = Array(level[start..<min(start + 20, level.count)])
                pages.append(interiorPage(children, headerSize: 0))
                next.append((pages.count, children.last?.lastRow ?? 0))
            }
            level = next
        }
        return level[0].page
    }

    private func leafPages(of rows: [(number: Int64, values: [SQLiteValue])], pages: inout [[UInt8]]) -> [(page: Int, lastRow: Int64)] {
        var leaves: [(page: Int, lastRow: Int64)] = []
        var cells: [[UInt8]] = []
        var lastRow: Int64 = 0
        func finish() {
            pages.append(page(kind: 13, cells: cells, lastChild: nil, headerSize: 0))
            leaves.append((pages.count, lastRow))
            cells = []
        }
        for row in rows {
            let cell = cell(of: row.values, number: row.number, pages: &pages)
            if 8 + cells.reduce(cell.count + 2, { $0 + $1.count + 2 }) > pageSize { finish() }
            cells.append(cell)
            lastRow = row.number
        }
        finish()
        return leaves
    }

    private func interiorPage(_ children: [(page: Int, lastRow: Int64)], headerSize: Int) -> [UInt8] {
        page(kind: 5, cells: children.dropLast().map { big32($0.page) + varint(UInt64($0.lastRow)) }, lastChild: children.last?.page, headerSize: headerSize)
    }

    private func page(kind: UInt8, cells: [[UInt8]], lastChild: Int?, headerSize: Int) -> [UInt8] {
        var content: [UInt8] = []
        var offsets: [Int] = []
        for cell in cells {
            content = cell + content
            offsets.append(pageSize - content.count)
        }
        var page = [UInt8](repeating: 0, count: headerSize)
        page.append(kind)
        for number in [0, cells.count, (pageSize - content.count) % 65_536] { page += big16(number) }
        page.append(0)
        if let lastChild { page += big32(lastChild) }
        for offset in offsets { page += big16(offset) }
        precondition(page.count + content.count <= pageSize, "A page of the made-up database is too full")
        page += [UInt8](repeating: 0, count: pageSize - page.count - content.count)
        page += content
        return page
    }

    /// The cell of a row, what does not fit in it on pages of its own.
    private func cell(of values: [SQLiteValue], number: Int64, pages: inout [[UInt8]]) -> [UInt8] {
        var types: [UInt8] = []
        var body: [UInt8] = []
        for value in values {
            switch value {
            case .null: types += varint(0)
            case .integer(0): types += varint(8)
            case .integer(1): types += varint(9)
            case .integer(let number):
                let size = Int8(exactly: number) != nil ? 1 : Int16(exactly: number) != nil ? 2 : Int32(exactly: number) != nil ? 4 : 8
                types += varint(size == 8 ? 6 : UInt64(size))
                body += big64(UInt64(bitPattern: number)).suffix(size)
            case .real(let number):
                types += varint(7)
                body += big64(number.bitPattern)
            case .text(let text):
                types += varint(UInt64(text.utf8.count * 2 + 13))
                body += Array(text.utf8)
            case .blob(let bytes):
                types += varint(UInt64(bytes.count * 2 + 12))
                body += bytes
            }
        }
        let headerSize = types.count + (types.count + 1 > 127 ? 2 : 1)
        let payload = varint(UInt64(headerSize)) + types + body
        let start = varint(UInt64(payload.count)) + varint(UInt64(bitPattern: number))
        guard payload.count > pageSize - 35 else { return start + payload }
        let smallest = (pageSize - 12) * 32 / 255 - 23
        let fitting = smallest + (payload.count - smallest) % (pageSize - 4)
        let local = fitting <= pageSize - 35 ? fitting : smallest
        let first = pages.count + 1
        let partStarts = Array(stride(from: local, to: payload.count, by: pageSize - 4))
        for (index, partStart) in partStarts.enumerated() {
            var page = big32(index + 1 < partStarts.count ? first + index + 1 : 0)
            page += payload[partStart..<min(partStart + pageSize - 4, payload.count)]
            page += [UInt8](repeating: 0, count: pageSize - page.count)
            pages.append(page)
        }
        var cell = start
        cell += payload[..<local]
        cell += big32(first)
        return cell
    }
}

private func varint(_ number: UInt64) -> [UInt8] {
    if number >= 1 << 56 {
        // Nine bytes: seven bits in each of the first eight, eight in the last.
        var bytes: [UInt8] = []
        for index in 0..<8 {
            let part = number >> UInt64(57 - 7 * index) & 0x7F
            bytes.append(UInt8(part) | 0x80)
        }
        bytes.append(UInt8(number & 0xFF))
        return bytes
    }
    var bytes = [UInt8(number & 0x7F)]
    var rest = number >> 7
    while rest > 0 {
        bytes.insert(UInt8(rest & 0x7F) | 0x80, at: 0)
        rest >>= 7
    }
    return bytes
}

private func big16(_ number: Int) -> [UInt8] {
    [UInt8(number >> 8 & 0xFF), UInt8(number & 0xFF)]
}

private func big32(_ number: Int) -> [UInt8] {
    big16(number >> 16) + big16(number)
}

private func big32(_ numbers: [Int]) -> [UInt8] {
    numbers.flatMap { big32($0) }
}

private func big64(_ number: UInt64) -> [UInt8] {
    (0..<8).map { index in UInt8(truncatingIfNeeded: number >> UInt64(56 - 8 * index)) }
}
