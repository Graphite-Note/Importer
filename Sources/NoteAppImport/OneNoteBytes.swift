/**
 * File: OneNoteBytes.swift
 * ------------------------
 * Layer: Note apps
 * Description: The small structures a OneNote section is made of, read from its bytes: numbers, GUIDs, the identifiers of
 *              objects, and the integers and identifiers of the form it is downloaded in. Every read is checked.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore

/// A GUID, kept as its sixteen bytes.
struct OneNoteGUID: Hashable, Sendable {
    /// The first eight bytes and the last eight, each as a number whose lowest byte comes first.
    var first: UInt64
    var last: UInt64

    static let zero = OneNoteGUID(first: 0, last: 0)

    init(first: UInt64, last: UInt64) {
        self.first = first
        self.last = last
    }

    /// The GUID written `{A-B-C-DE}`, its last two parts together as one number.
    init(_ partA: UInt32, _ partB: UInt16, _ partC: UInt16, _ partDE: UInt64) {
        first = UInt64(partA) | UInt64(partB) << 32 | UInt64(partC) << 48
        last = partDE.byteSwapped
    }

    /// The GUID `text` starts with, in braces or without them. `nil` when there is none.
    init?(_ text: some StringProtocol) {
        var digits: [UInt8] = []
        for (index, byte) in text.utf8.enumerated() {
            if digits.count == 32 { break }
            if index == 0, byte == 0x7B { continue }
            if byte == 0x2D {
                guard [8, 12, 16, 20].contains(digits.count) else { return nil }
                continue
            }
            switch byte {
            case 0x30...0x39: digits.append(byte - 0x30)
            case 0x41...0x46: digits.append(byte - 0x41 + 10)
            case 0x61...0x66: digits.append(byte - 0x61 + 10)
            default: return nil
            }
        }
        guard digits.count == 32 else { return nil }
        func number(_ range: Range<Int>) -> UInt64 { digits[range].reduce(0) { $0 << 4 | UInt64($1) } }
        self.init(UInt32(number(0..<8)), UInt16(number(8..<12)), UInt16(number(12..<16)), number(16..<32))
    }

    static func ^ (left: OneNoteGUID, right: OneNoteGUID) -> OneNoteGUID {
        OneNoteGUID(first: left.first ^ right.first, last: left.last ^ right.last)
    }
}

/// What names an object, an object space, a revision or a context: a GUID and a number (an ExtendedGUID, MS-ONESTORE 2.2.1).
struct OneNoteIdentifier: Hashable, Sendable {
    var guid: OneNoteGUID
    var number: UInt32

    static let null = OneNoteIdentifier(guid: .zero, number: 0)

    var isNull: Bool {
        self == .null
    }
}

/// A part of a file.
struct OneNoteRange: Hashable, Sendable {
    var offset: UInt64
    var count: UInt64

    /// Where it ends, `nil` past the largest number.
    var end: UInt64? {
        let (end, overflows) = offset.addingReportingOverflow(count)
        return overflows ? nil : end
    }
}

/// Reads numbers and structures one after another from bytes, and throws where they end too early.
struct OneNoteByteReader: Sendable {
    private let bytes: [UInt8]
    private(set) var position: Int
    private let end: Int

    init(_ bytes: [UInt8]) {
        self.init(bytes, from: 0, to: bytes.count)
    }

    private init(_ bytes: [UInt8], from start: Int, to end: Int) {
        self.bytes = bytes
        position = start
        self.end = end
    }

    /// How many bytes are left.
    var left: Int {
        end - position
    }

    static let endsEarly = ReportedError("a part of it ends too early")

    private mutating func advance(_ count: Int) throws -> Int {
        guard count >= 0, count <= left else { throw OneNoteByteReader.endsEarly }
        defer { position += count }
        return position
    }

    mutating func skip(_ count: Int) throws {
        _ = try advance(count)
    }

    mutating func bytes(_ count: Int) throws -> [UInt8] {
        let start = try advance(count)
        return Array(bytes[start..<(start + count)])
    }

    /// The next `count` bytes as a reader of their own.
    mutating func part(_ count: Int) throws -> OneNoteByteReader {
        let start = try advance(count)
        return OneNoteByteReader(bytes, from: start, to: start + count)
    }

    /// A number of `count` bytes, at most eight, the lowest first.
    mutating func number(ofByteCount count: Int) throws -> UInt64 {
        let start = try advance(count)
        var value: UInt64 = 0
        for index in 0..<min(count, 8) { value |= UInt64(bytes[start + index]) << UInt64(8 * index) }
        return value
    }

    mutating func uint8() throws -> UInt8 {
        bytes[try advance(1)]
    }

    mutating func uint16() throws -> UInt16 {
        UInt16(truncatingIfNeeded: try number(ofByteCount: 2))
    }

    mutating func uint32() throws -> UInt32 {
        UInt32(truncatingIfNeeded: try number(ofByteCount: 4))
    }

    mutating func uint64() throws -> UInt64 {
        try number(ofByteCount: 8)
    }

    mutating func guid() throws -> OneNoteGUID {
        OneNoteGUID(first: try uint64(), last: try uint64())
    }

    /// An ExtendedGUID as a revision store holds it: 20 bytes (MS-ONESTORE 2.2.1).
    mutating func identifier() throws -> OneNoteIdentifier {
        OneNoteIdentifier(guid: try guid(), number: try uint32())
    }

    /// `count` characters of UTF-16.
    mutating func text(ofUnitCount count: Int) throws -> String {
        guard count <= left / 2 else { throw OneNoteByteReader.endsEarly }
        return OneNoteText.utf16(try bytes(count * 2))
    }

    // MARK: The packed forms of a downloaded section (MS-FSSHTTPB)

    /// A compact unsigned 64-bit integer (2.2.1.1): the lowest bit set in its first byte tells its size.
    mutating func compactInteger() throws -> UInt64 {
        let start = try uint8()
        guard start != 0 else { return 0 }
        let extra = start.trailingZeroBitCount
        if extra == 7 { return try uint64() }
        let rest = try number(ofByteCount: extra)
        return (UInt64(start) | rest << 8) >> UInt64(extra + 1)
    }

    /// An Extended GUID (2.2.1.7), in one of five sizes.
    mutating func packedIdentifier() throws -> OneNoteIdentifier {
        let start = UInt32(try uint8())
        let number: UInt32
        if start == 0 {
            return .null
        } else if start & 0b111 == 4 {
            number = start >> 3
        } else if start & 0b11_1111 == 32 {
            let rest = UInt32(try uint8())
            number = (start | rest << 8) >> 6
        } else if start & 0b111_1111 == 64 {
            let rest = UInt32(try uint16())
            number = (start | rest << 8) >> 7
        } else if start == 128 {
            number = try uint32()
        } else {
            throw ReportedError("an identifier in it is damaged")
        }
        return OneNoteIdentifier(guid: try guid(), number: number)
    }

    /// An Extended GUID Array (2.2.1.8).
    mutating func packedIdentifiers() throws -> [OneNoteIdentifier] {
        let count = try compactInteger()
        // The shortest is one byte.
        guard count <= UInt64(left) else { throw OneNoteByteReader.endsEarly }
        var identifiers: [OneNoteIdentifier] = []
        for _ in 0..<Int(count) { identifiers.append(try packedIdentifier()) }
        return identifiers
    }

    /// A Cell ID (2.2.1.10): the context, then the object space.
    mutating func cell() throws -> OneNoteCell {
        OneNoteCell(context: try packedIdentifier(), space: try packedIdentifier())
    }

    /// A Cell ID Array (2.2.1.11).
    mutating func cells() throws -> [OneNoteCell] {
        let count = try compactInteger()
        guard count <= UInt64(left / 2) else { throw OneNoteByteReader.endsEarly }
        var cells: [OneNoteCell] = []
        for _ in 0..<Int(count) { cells.append(try cell()) }
        return cells
    }

    /// Passes over a Serial Number (2.2.1.9), which only a server needs.
    mutating func skipSerialNumber() throws {
        switch try uint8() {
        case 0: break
        case 128: try skip(24)
        default: throw ReportedError("a serial number in it is damaged")
        }
    }
}

/// What names an object space in a context, in a downloaded section.
struct OneNoteCell: Hashable, Sendable {
    var context: OneNoteIdentifier
    var space: OneNoteIdentifier
}

/// A section's file read by range, with a limit to how much is read in all: the parts of a crafted file may lie over each
/// other, so that few bytes would stand for very many.
struct OneNoteSource: Sendable {
    let base: any RandomAccessSource
    private var bytesLeft: UInt64
    private var window: [UInt8] = []
    private var windowOffset: UInt64 = 0

    /// How often a file may be read over. A sound one is read about twice: its lists and objects once each time it is opened.
    private static let readingFactor: UInt64 = 16
    /// What a small file may be read in any case: its parts can lie scattered, and each costs a window.
    private static let smallestAllowance: UInt64 = 64 << 20
    private static let windowSize = 4_096

    init(_ base: any RandomAccessSource) {
        self.base = base
        let (whole, overflows) = base.size.multipliedReportingOverflow(by: OneNoteSource.readingFactor)
        bytesLeft = overflows ? .max : max(whole, OneNoteSource.smallestAllowance)
    }

    var size: UInt64 {
        base.size
    }

    private mutating func spend(_ count: Int) throws {
        guard UInt64(count) <= bytesLeft else { throw ReportedError("its parts lie over each other") }
        bytesLeft -= UInt64(count)
    }

    /// Whether `range` lies in the file.
    func holds(_ range: OneNoteRange) -> Bool {
        range.end.map { $0 <= size } ?? false
    }

    /// The bytes of `range`, all of them.
    mutating func bytes(_ range: OneNoteRange) async throws -> [UInt8] {
        guard holds(range), let count = Int(exactly: range.count) else { throw ReportedError("a part of it lies past its end") }
        try spend(count)
        return try await readExactly(from: base, at: range.offset, count: count)
    }

    /// A reader of the bytes from `offset`, `count` of them or fewer where the file ends. For parts read one after another.
    mutating func reader(at offset: UInt64, upTo count: Int) async throws -> OneNoteByteReader {
        guard offset <= size else { throw ReportedError("a part of it lies past its end") }
        let wanted = Int(min(UInt64(count), size - offset))
        if offset < windowOffset || offset - windowOffset > UInt64(window.count) || window.count - Int(offset - windowOffset) < wanted {
            let loaded = Int(min(UInt64(max(count, OneNoteSource.windowSize)), size - offset))
            try spend(loaded)
            window = try await readExactly(from: base, at: offset, count: loaded)
            windowOffset = offset
        }
        var reader = OneNoteByteReader(window)
        try reader.skip(Int(offset - windowOffset))
        return try reader.part(wanted)
    }
}
