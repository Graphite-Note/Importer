/**
 * File: SQLiteFileReaderTests.swift
 * ---------------------------------
 * Layer: Tests
 * Description: The reader of SQLite files on made-up databases: every kind of value, rows over several pages, trees of
 *              pages, the write-ahead log, and files that are damaged or crafted to mislead it.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore
@testable import NoteAppImport
import Testing

@Suite("SQLite files read without SQLite")
struct SQLiteFileReaderTests {
    private func rows(_ database: [UInt8], log: [UInt8]? = nil, table name: String = "MADE") async throws -> (rows: [[SQLiteValue]], damage: Int) {
        let file = try await SQLiteFile.open(MemoryRandomAccessSource(database), writeAheadLog: log.map { MemoryRandomAccessSource($0) })
        let (tables, damage) = try await file.tables()
        guard let table = tables.first(where: { $0.name == name }) else { return ([], damage.count) }
        var scan = SQLiteTableScan(file: file, table: table, columns: Array(table.columns.indices))
        var rows: [[SQLiteValue]] = []
        while let row = await scan.next() { rows.append(row.values) }
        return (rows, damage.count + scan.damage.count)
    }

    private func database(_ values: [[SQLiteValue]], pageSize: Int = 512) -> [UInt8] {
        let rows = values.enumerated().map { (number: Int64($0.offset + 1), values: $0.element) }
        return SQLiteFileBuilder(pageSize: pageSize, tables: [SQLiteFileBuilder.Table(name: "MADE", columns: ["Z_PK", "ONE", "TWO"], rows: rows)]).bytes()
    }

    @Test("Every kind and size of value")
    func values() async throws {
        let values: [SQLiteValue] = [.null, .integer(0), .integer(1), .integer(-1), .integer(127), .integer(-32_768), .integer(8_388_608), .integer(.max), .integer(.min),
                                     .real(-0.5), .real(727_000_000.25), .text(""), .text("naïve 日本 🎉"), .blob([]), .blob([0, 255])]
        let read = try await rows(database(values.map { [.null, $0, .text("after")] }))
        #expect(read.damage == 0)
        #expect(read.rows == values.enumerated().map { [.integer(Int64($0.offset + 1)), $0.element, .text("after")] })
    }

    @Test("Rows larger than a page, at each size about where they spill", arguments: [512, 1_024, 4_096, 65_536])
    func overflow(pageSize: Int) async throws {
        let sizes = [pageSize - 60, pageSize - 45, pageSize - 40, pageSize - 35, pageSize, 2 * pageSize, 5 * pageSize + 17, 300_000]
        let values: [[SQLiteValue]] = sizes.map { size in [.null, .blob((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 7) }), .integer(Int64(size))] }
        let read = try await rows(database(values, pageSize: pageSize))
        #expect(read.damage == 0)
        #expect(read.rows.map { $0[1] } == values.map { $0[1] })
        #expect(read.rows.map { $0[2] } == values.map { $0[2] })
    }

    @Test("A tree of pages three levels deep, its rows in their order")
    func deepTree() async throws {
        let values: [[SQLiteValue]] = (0..<5_000).map { [.null, .integer(Int64($0)), .text("row \($0)")] }
        let read = try await rows(database(values))
        #expect(read.damage == 0)
        #expect(read.rows.map { $0[1] } == values.map { $0[1] })
    }

    @Test("Changes still in the log are read, those not committed are not")
    func log() async throws {
        let old = database((0..<200).map { [.null, .integer($0), .text("old")] })
        let new = database((0..<900).map { [.null, .integer($0), .text($0 % 2 == 0 ? "new" : "old")] })
        let pageOfRows = [UInt8](new[1_024..<1_536])
        let log = SQLiteFileBuilder.writeAheadLog(from: old, to: new, pageSize: 512, uncommitted: [(page: 1, bytes: pageOfRows), (page: 3, bytes: pageOfRows)])
        #expect(try await rows(old).rows.count == 200)
        let read = try await rows(old, log: log)
        #expect(read.rows.count == 900 && read.damage == 0)
        #expect(read.rows[0][2] == .text("new"))
        // The database itself may still be empty, all of it in the log.
        #expect(try await rows([], log: SQLiteFileBuilder.writeAheadLog(from: [], to: new, pageSize: 512)).rows.count == 900)
        // A log cut inside the only change it holds leaves the database as it was.
        #expect(try await rows(old, log: Array(log.prefix(log.count / 2))).rows.count == 200)
        var damaged = log
        damaged[32 + 24 + 5] ^= 1
        #expect(try await rows(old, log: damaged).rows.count == 200)
    }

    @Test("A log that is none is told apart")
    func strangeLog() async throws {
        let database = database([[.null, .integer(7), .null]])
        for log in [[UInt8](repeating: 9, count: 600), Array(SQLiteFileBuilder.writeAheadLog(from: [], to: database, pageSize: 512).prefix(20)) + [UInt8](repeating: 0, count: 40)] {
            let file = try await SQLiteFile.open(MemoryRandomAccessSource(database), writeAheadLog: MemoryRandomAccessSource(log))
            #expect(file.unreadLogReason != nil)
        }
        #expect(try await rows(database, log: [1, 2, 3]).rows.count == 1)
    }

    @Test("The columns of a table from its statement")
    func columns() {
        let (names, rowNumber) = SQLiteFile.columns(ofCreateStatement: """
            CREATE TABLE "a" ( one VARCHAR(1, 2) DEFAULT ',)', "two, (x" TEXT, Z_PK integer primary key, [three] BLOB, `four`, \
            CHECK (one > 1), CONSTRAINT x UNIQUE (one), PRIMARY KEY (one))
            """)
        #expect(names == ["ONE", "TWO, (X", "Z_PK", "THREE", "FOUR"])
        #expect(rowNumber == 2)
        #expect(SQLiteFile.columns(ofCreateStatement: "CREATE TABLE x").names.isEmpty)
        #expect(SQLiteFile.columns(ofCreateStatement: "((((").names.count <= 1)
    }

    @Test("Files that are no database")
    func noDatabase() async {
        for bytes in [[], [1, 2, 3], [UInt8](repeating: 0, count: 4_096), Array("SQLite format 3\u{0}".utf8) + [UInt8](repeating: 0, count: 84)] as [[UInt8]] {
            await #expect(throws: SQLiteFileError.self) { try await rows(bytes) }
        }
    }

    /// The page of a database of 512-byte pages that starts with `kind`, by its place in the file.
    private func pages(_ database: [UInt8], kind: UInt8) -> [Int] {
        stride(from: 512, to: database.count, by: 512).filter { database[$0] == kind }
    }

    @Test("Pages that lead back to themselves end, and are counted")
    func cycles() async throws {
        let whole = database((0..<2_000).map { [.null, .integer($0), .text("a row of a table")] })
        let interior = pages(whole, kind: 5)
        #expect(interior.count > 2)
        for start in interior {
            var crafted = whole
            // Every child, and the last one, is the page itself.
            for cell in 0..<(Int(crafted[start + 3]) << 8 | Int(crafted[start + 4])) {
                let place = start + (Int(crafted[start + 12 + 2 * cell]) << 8 | Int(crafted[start + 13 + 2 * cell]))
                crafted.replaceSubrange(place..<(place + 4), with: [0, 0, 0, UInt8(start / 512 + 1)])
            }
            crafted.replaceSubrange((start + 8)..<(start + 12), with: [0, 0, 0, UInt8(start / 512 + 1)])
            let read = try await rows(crafted)
            #expect(read.damage > 0 && read.rows.count < 2_000)
        }
    }

    @Test("Overflow pages that name themselves give no more than the database has")
    func overflowCycle() async throws {
        let whole = database([[.null, .blob([UInt8](repeating: 7, count: 5_000)), .integer(3)]])
        for start in stride(from: 512, to: whole.count, by: 512) where whole[start] == 0 {
            var crafted = whole
            crafted.replaceSubrange(start..<(start + 4), with: [0, 0, 0, UInt8(start / 512 + 1)])
            let read = try await rows(crafted)
            #expect(read.rows.count + read.damage == 1)
        }
    }

    @Test("Numbers that claim more than there is, at every byte of a page")
    func hugeNumbers() async throws {
        let whole = database([[.null, .text("one"), .blob([1, 2, 3])], [.null, .blob([UInt8](repeating: 7, count: 900)), .integer(3)]])
        for place in 0..<whole.count {
            for bytes in [[UInt8](repeating: 0xFF, count: 9), [0xFF], [0]] where place + bytes.count <= whole.count {
                var crafted = whole
                crafted.replaceSubrange(place..<(place + bytes.count), with: bytes)
                _ = try? await rows(crafted)
            }
        }
        for count in stride(from: 0, to: whole.count, by: 37) { _ = try? await rows(Array(whole.prefix(count))) }
    }

    @Test("Random bytes after a sound header")
    func randomPages() async throws {
        var generator = SeededGenerator(state: 11)
        let whole = database((0..<40).map { [.null, .integer($0), .text("a row")] })
        for _ in 0..<300 {
            var crafted = whole
            for _ in 0..<20 { crafted[Int.random(in: 100..<crafted.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator) }
            let read = try? await rows(crafted)
            #expect((read?.rows.count ?? 0) <= 10_000)
        }
    }
}

/// Random numbers that are the same in every run.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ state >> 29
    }
}
