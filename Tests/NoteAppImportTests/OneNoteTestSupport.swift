/**
 * File: OneNoteTestSupport.swift
 * ------------------------------
 * Layer: Tests
 * Description: Writes made-up sections of OneNote in both forms the published documents give them, the revision store of
 *              a disk ([MS-ONESTORE] 2) and the package of a download ([MS-ONESTORE] 2.7 and 2.8, [MS-FSSHTTPB] 2.2.1).
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore
@testable import NoteAppImport

// MARK: - Bytes

/// Bytes written one number after another, the lowest byte of each first.
struct LittleEndianBytes {
    private(set) var bytes: [UInt8] = []

    init() {}

    mutating func add(_ number: UInt64, count: Int) {
        for index in 0..<count {
            let shift = UInt64(8 * index)
            bytes.append(UInt8(truncatingIfNeeded: number >> shift))
        }
    }

    mutating func add8(_ number: Int) { add(UInt64(number), count: 1) }
    mutating func add16(_ number: Int) { add(UInt64(number), count: 2) }
    mutating func add32(_ number: UInt32) { add(UInt64(number), count: 4) }
    mutating func add64(_ number: UInt64) { add(number, count: 8) }
    mutating func add(_ more: [UInt8]) { bytes.append(contentsOf: more) }

    mutating func add(_ guid: OneNoteGUID) {
        add64(guid.first)
        add64(guid.last)
    }

    /// An ExtendedGUID (2.2.1).
    mutating func add(_ identifier: OneNoteIdentifier) {
        add(identifier.guid)
        add32(identifier.number)
    }

    /// Zeros up to a multiple of `size`.
    mutating func pad(to size: Int) {
        while bytes.count % size != 0 { bytes.append(0) }
    }
}

/// The bytes written as hexadecimal numbers with spaces between them.
func hexadecimalBytes(_ text: String) -> [UInt8] {
    text.split(whereSeparator: { $0 == " " || $0 == "\n" }).map { UInt8($0, radix: 16)! }
}

/// The GUID `text` writes.
func guid(_ text: String) -> OneNoteGUID {
    OneNoteGUID(text)!
}

// MARK: - A made-up section

/// The value of a property, as MS-ONESTORE 2.6.6 lists them.
enum OneNoteTestValue {
    case nothing
    case flag(Bool)
    case byte(UInt8)
    case short(UInt16)
    case integer(UInt32)
    case long(UInt64)
    case data([UInt8])
    case object(OneNoteIdentifier)
    case objects([OneNoteIdentifier])
    case space(OneNoteIdentifier)
    case spaces([OneNoteIdentifier])
    case contexts([OneNoteIdentifier])
    case sets([[OneNoteTestProperty]])
    case set([OneNoteTestProperty])

    /// Text of UTF-16 with a zero after it (WzInAtom, MS-ONE 2.2.9).
    static func text(_ text: String) -> OneNoteTestValue {
        var bytes = LittleEndianBytes()
        for unit in text.utf16 { bytes.add16(Int(unit)) }
        bytes.add16(0)
        return .data(bytes.bytes)
    }

    static func distance(_ number: Float) -> OneNoteTestValue {
        .integer(number.bitPattern)
    }

    static func guid(_ guid: OneNoteGUID) -> OneNoteTestValue {
        var bytes = LittleEndianBytes()
        bytes.add(guid)
        return .data(bytes.bytes)
    }

    static func integers(_ numbers: [UInt32]) -> OneNoteTestValue {
        var bytes = LittleEndianBytes()
        for number in numbers { bytes.add32(number) }
        return .data(bytes.bytes)
    }

    /// The number of the value's type, in the upper bits of its PropertyID.
    var type: UInt32 {
        switch self {
        case .nothing: return 0x1
        case .flag: return 0x2
        case .byte: return 0x3
        case .short: return 0x4
        case .integer: return 0x5
        case .long: return 0x6
        case .data: return 0x7
        case .object: return 0x8
        case .objects: return 0x9
        case .space: return 0xA
        case .spaces: return 0xB
        case .contexts: return 0xD
        case .sets: return 0x10
        case .set: return 0x11
        }
    }
}

struct OneNoteTestProperty {
    var identifier: UInt32
    var value: OneNoteTestValue

    init(_ identifier: UInt32, _ value: OneNoteTestValue) {
        self.identifier = identifier
        self.value = value
    }
}

struct OneNoteTestObject {
    var identifier: OneNoteIdentifier
    var kind: UInt32
    var properties: [OneNoteTestProperty]
    /// The bytes of a file.
    var file: [UInt8]?
    /// The name of a file beside the section, for the form of a disk.
    var fileName: String?

    init(_ identifier: OneNoteIdentifier, _ kind: UInt32, _ properties: [OneNoteTestProperty] = [], file: [UInt8]? = nil, fileName: String? = nil) {
        self.identifier = identifier
        self.kind = kind
        self.properties = properties
        self.file = file
        self.fileName = fileName
    }
}

/// The object that takes a role in an object space.
struct OneNoteTestRoot {
    var role: UInt32
    var object: OneNoteIdentifier
}

/// An object space: a page, or the section itself.
struct OneNoteTestSpace {
    var identifier: OneNoteIdentifier
    var roots: [OneNoteTestRoot]
    /// The objects each revision adds or changes, the oldest first. Each depends on the one before it.
    var revisions: [[OneNoteTestObject]]
    var isEncrypted: Bool

    init(_ identifier: OneNoteIdentifier, roots: [OneNoteTestRoot], revisions: [[OneNoteTestObject]], isEncrypted: Bool = false) {
        self.identifier = identifier
        self.roots = roots
        self.revisions = revisions
        self.isEncrypted = isEncrypted
    }
}

/// The references of an object and its properties, as an ObjectSpaceObjectPropSet (2.6.1).
struct OneNoteTestPropertySet {
    private(set) var objects: [OneNoteIdentifier] = []
    private(set) var spaces: [OneNoteIdentifier] = []
    private(set) var contexts: [OneNoteIdentifier] = []
    private var set: [UInt8] = []

    init(_ properties: [OneNoteTestProperty]) {
        var data = LittleEndianBytes()
        write(properties, to: &data)
        set = data.bytes
    }

    private mutating func write(_ properties: [OneNoteTestProperty], to data: inout LittleEndianBytes) {
        data.add16(properties.count)
        for property in properties {
            var identifier = property.identifier & 0x3FF_FFFF
            identifier |= property.value.type << 26
            if case .flag(true) = property.value { identifier |= 1 << 31 }
            data.add32(identifier)
        }
        for property in properties {
            switch property.value {
            case .nothing, .flag: break
            case .byte(let number): data.add8(Int(number))
            case .short(let number): data.add16(Int(number))
            case .integer(let number): data.add32(number)
            case .long(let number): data.add64(number)
            case .data(let bytes):
                data.add32(UInt32(bytes.count))
                data.add(bytes)
            case .object(let object): objects.append(object)
            case .objects(let list):
                data.add32(UInt32(list.count))
                objects.append(contentsOf: list)
            case .space(let space): spaces.append(space)
            case .spaces(let list):
                data.add32(UInt32(list.count))
                spaces.append(contentsOf: list)
            case .contexts(let list):
                data.add32(UInt32(list.count))
                contexts.append(contentsOf: list)
            case .sets(let sets):
                data.add32(UInt32(sets.count))
                // The kind of every element, which is a property set (2.6.9).
                if !sets.isEmpty { data.add32(0x11 << 26) }
                for set in sets { write(set, to: &data) }
            case .set(let set): write(set, to: &data)
            }
        }
    }

    /// The structure's bytes, each reference written as the CompactID `compact` gives it.
    func bytes(compact: (OneNoteIdentifier) -> UInt32) -> [UInt8] {
        var data = LittleEndianBytes()
        func add(_ list: [OneNoteIdentifier], flags: UInt32) {
            data.add32(UInt32(list.count) | flags)
            for identifier in list { data.add32(compact(identifier)) }
        }
        let hasSpaces = !spaces.isEmpty || !contexts.isEmpty
        let withoutSpaces: UInt32 = 0x8000_0000, withContexts: UInt32 = 0x4000_0000
        add(objects, flags: hasSpaces ? 0 : withoutSpaces)
        if hasSpaces {
            add(spaces, flags: contexts.isEmpty ? 0 : withContexts)
            if !contexts.isEmpty { add(contexts, flags: 0) }
        }
        data.add(set)
        data.pad(to: 8)
        return data.bytes
    }
}

// MARK: - The form of a disk

/// A part of a file being written.
struct OneNoteTestPlace {
    var offset: Int
    var count: Int
}

/// Writes a section as a revision store.
struct OneNoteStoreWriter {
    private(set) var bytes: [UInt8]
    /// How many nodes each fragment of a list holds, for lists of several fragments.
    private let nodesPerFragment: Int
    /// Nodes after those the log counts, as an unfinished transaction leaves them.
    private let unfinishedNodes: [[UInt8]]
    /// Whether the log counts the nodes that only end a fragment.
    private let countsTerminators: Bool
    private var counts: [(list: UInt32, count: UInt32)] = []
    private var nextList: UInt32 = 0x10
    private var files: [(guid: OneNoteGUID, place: OneNoteTestPlace)] = []

    init(nodesPerFragment: Int, unfinishedNodes: [[UInt8]], countsTerminators: Bool) {
        bytes = [UInt8](repeating: 0, count: 1_024)
        self.nodesPerFragment = nodesPerFragment
        self.unfinishedNodes = unfinishedNodes
        self.countsTerminators = countsTerminators
    }

    /// The bytes of `section`, whose first space is the section itself.
    static func bytes(_ section: [OneNoteTestSpace], nodesPerFragment: Int = 10_000, unfinishedNodes: [[UInt8]] = [], countsTerminators: Bool = false) -> [UInt8] {
        var writer = OneNoteStoreWriter(nodesPerFragment: nodesPerFragment, unfinishedNodes: unfinishedNodes, countsTerminators: countsTerminators)
        writer.write(section)
        return writer.bytes
    }

    private mutating func write(_ section: [OneNoteTestSpace]) {
        var root: [[UInt8]] = []
        for (index, space) in section.enumerated() {
            let list = writeSpace(space)
            root.append(OneNoteStoreWriter.node(0x008, reference: list, base: 2) { data in data.add(space.identifier) })
            if index == 0 { root.append(OneNoteStoreWriter.node(0x004) { data in data.add(space.identifier) }) }
        }
        if !files.isEmpty {
            var nodes: [[UInt8]] = []
            for file in files { nodes.append(OneNoteStoreWriter.node(0x094, reference: file.place, base: 1) { data in data.add(file.guid) }) }
            let list = writeList(nodes)
            root.append(OneNoteStoreWriter.node(0x090, reference: list, base: 2))
        }
        let rootList = writeList(root)
        let log = writeLog()
        let header = OneNoteStoreWriter.header(root: rootList, log: log, transactionCount: 2, length: bytes.count)
        bytes.replaceSubrange(0..<header.count, with: header)
    }

    private mutating func append(_ part: [UInt8]) -> OneNoteTestPlace {
        while bytes.count % 8 != 0 { bytes.append(0) }
        let offset = bytes.count
        bytes.append(contentsOf: part)
        return OneNoteTestPlace(offset: offset, count: part.count)
    }

    /// A FileNode (2.4.3): its number, its size, the sizes of its reference, and what it says of itself. A reference is
    /// written in the shortest form where it fits, as in the example of 3.2.
    static func node(_ kind: UInt32, reference: OneNoteTestPlace? = nil, base: UInt32 = 0, _ body: (inout LittleEndianBytes) -> Void = { _ in }) -> [UInt8] {
        var data = LittleEndianBytes()
        // The form of a node without a reference, in the example: four bytes and four.
        var formats: UInt32 = 1
        if let reference {
            let isWhole = reference.offset % 8 == 0 && reference.count % 8 == 0
            if isWhole, reference.offset / 8 < 0xFFFF, reference.count / 8 <= 0xFF {
                data.add16(reference.offset / 8)
                data.add8(reference.count / 8)
                formats = 0b1010
            } else {
                data.add64(UInt64(reference.offset))
                data.add32(UInt32(reference.count))
                formats = 0
            }
        }
        body(&data)
        var header = kind
        header |= UInt32(data.bytes.count + 4) << 10
        header |= formats << 23
        header |= base << 27
        header |= 0x8000_0000
        var node = LittleEndianBytes()
        node.add32(header)
        node.add(data.bytes)
        return node.bytes
    }

    /// A FileNodeListFragment (2.4.1) of `size` bytes, or as many as its nodes need.
    static func fragment(list: UInt32, sequence: UInt32, nodes: [[UInt8]], next: OneNoteTestPlace?, size: Int = 0) -> [UInt8] {
        var data = LittleEndianBytes()
        data.add64(0xA456_7AB1_F5F7_F4C4)
        data.add32(list)
        data.add32(sequence)
        for node in nodes { data.add(node) }
        while data.bytes.count + 20 < size || (data.bytes.count + 20) % 8 != 0 { data.add8(0) }
        if let next {
            data.add64(UInt64(next.offset))
            data.add32(UInt32(next.count))
        } else {
            // fcrNil: every bit of the offset, and no size.
            data.add64(.max)
            data.add32(0)
        }
        data.add64(0x8BC2_15C3_8233_BA4B)
        return data.bytes
    }

    /// Writes a list in as many fragments as it takes, the last first, as each names the next.
    private mutating func writeList(_ nodes: [[UInt8]]) -> OneNoteTestPlace {
        let list = nextList
        nextList += 1
        var parts: [[[UInt8]]] = []
        var start = 0
        repeat {
            let end = min(nodes.count, start + nodesPerFragment)
            parts.append(Array(nodes[start..<end]))
            start = end
        } while start < nodes.count
        let terminatorCount = countsTerminators ? parts.count - 1 : 0
        counts.append((list, UInt32(nodes.count + terminatorCount)))
        parts[parts.count - 1].append(contentsOf: unfinishedNodes)
        var next: OneNoteTestPlace?
        for (index, part) in parts.enumerated().reversed() {
            var whole = part
            // ChunkTerminatorFND: the list goes on elsewhere.
            if next != nil { whole.append(OneNoteStoreWriter.node(0x0FF)) }
            next = append(OneNoteStoreWriter.fragment(list: list, sequence: UInt32(index), nodes: whole, next: next, size: next == nil ? 64 : 0))
        }
        return next!
    }

    /// The log of two transactions: an older length of each list, then the true one, and a third that was never finished.
    private mutating func writeLog() -> OneNoteTestPlace {
        var second = LittleEndianBytes()
        for (list, count) in counts {
            second.add32(list)
            second.add32(count)
        }
        second.add32(1)
        second.add32(0)
        second.add32(0x10)
        second.add32(9_999)
        second.add64(.max)
        second.add32(0)
        let next = append(second.bytes)
        var first = LittleEndianBytes()
        for (list, _) in counts {
            first.add32(list)
            first.add32(1)
        }
        first.add32(1)
        first.add32(0)
        first.add64(UInt64(next.offset))
        first.add32(UInt32(next.count))
        return append(first.bytes)
    }

    /// The header (2.3.1) up to the length of the file.
    static func header(root: OneNoteTestPlace, log: OneNoteTestPlace, transactionCount: UInt32, length: Int) -> [UInt8] {
        var data = LittleEndianBytes()
        data.add(guid("{7B5C52E4-D88C-4DA7-AEB1-5378D02996D3}"))
        data.add(guid("{11111111-2222-3333-4444-555555555555}"))
        data.add(OneNoteGUID.zero)
        data.add(guid("{109ADD3F-911B-49F5-A5D0-1791EDC8AED8}"))
        for _ in 0..<4 { data.add32(42) }
        data.add64(0)
        data.add64(0xFFFF_FFFF)
        data.add32(transactionCount)
        data.add32(0)
        data.add64(0)
        data.add64(0xFFFF_FFFF)
        data.add64(0)
        data.add(OneNoteGUID.zero)
        data.add32(0)
        data.add64(.max)
        data.add32(0)
        data.add64(UInt64(log.offset))
        data.add32(UInt32(log.count))
        data.add64(UInt64(root.offset))
        data.add32(UInt32(root.count))
        data.add64(.max)
        data.add32(0)
        data.add64(UInt64(length))
        return data.bytes
    }

    private mutating func writeSpace(_ space: OneNoteTestSpace) -> OneNoteTestPlace {
        typealias Writer = OneNoteStoreWriter
        var nodes: [[UInt8]] = []
        nodes.append(Writer.node(0x014) { data in
            data.add(space.identifier)
            data.add32(0)
        })
        var before = OneNoteIdentifier.null
        for (index, objects) in space.revisions.enumerated() {
            let revision = OneNoteTestSpace.revision(index, of: space)
            let dependsOn = before
            nodes.append(Writer.node(0x01E) { data in
                data.add(revision)
                data.add(dependsOn)
                data.add32(1)
                data.add16(space.isEncrypted ? 2 : 0)
            })
            let group = OneNoteTestSpace.group(of: revision)
            let list = writeGroup(objects, identifier: group, isEncrypted: space.isEncrypted)
            nodes.append(Writer.node(0x0B0, reference: list, base: 2) { data in data.add(group) })
            for root in space.roots {
                nodes.append(Writer.node(0x05A) { data in
                    data.add(root.object)
                    data.add32(root.role)
                })
            }
            nodes.append(Writer.node(0x01C))
            before = revision
        }
        let revisions = writeList(nodes)
        let start = Writer.node(0x00C) { data in data.add(space.identifier) }
        return writeList([start, Writer.node(0x010, reference: revisions, base: 2)])
    }

    private mutating func writeGroup(_ objects: [OneNoteTestObject], identifier: OneNoteIdentifier, isEncrypted: Bool) -> OneNoteTestPlace {
        typealias Writer = OneNoteStoreWriter
        // The table of the GUIDs the CompactIDs of this group name (2.1.3 and 2.2.2).
        var places: [OneNoteGUID: UInt32] = [:]
        var table: [OneNoteGUID] = []
        func compact(_ identifier: OneNoteIdentifier) -> UInt32 {
            if identifier.isNull { return 0 }
            let place = places[identifier.guid] ?? UInt32(table.count)
            if place == table.count {
                places[identifier.guid] = place
                table.append(identifier.guid)
            }
            return place << 8 | identifier.number
        }
        var declarations: [[UInt8]] = []
        for object in objects {
            let own = compact(object.identifier)
            if object.file != nil || object.fileName != nil {
                var reference = "<file>" + (object.fileName ?? "")
                if let file = object.file {
                    let guid = OneNoteGUID(first: UInt64(files.count + 1), last: 7)
                    files.append((guid, append(Writer.storedFile(file))))
                    reference = "<ifndf>" + Writer.text(of: guid)
                }
                declarations.append(Writer.node(0x072) { data in
                    data.add32(own)
                    data.add32(object.kind)
                    data.add8(1)
                    for text in [reference, ".png"] {
                        data.add32(UInt32(text.utf16.count))
                        for unit in text.utf16 { data.add16(Int(unit)) }
                    }
                })
                continue
            }
            var properties = OneNoteTestPropertySet(object.properties).bytes(compact: compact)
            // Nothing of an encrypted object can be read.
            if isEncrypted { properties = properties.map { byte in byte ^ 0xA5 } }
            let place = append(properties)
            declarations.append(Writer.node(0x0A4, reference: place, base: 1) { data in
                data.add32(own)
                data.add32(object.kind)
                data.add8(1)
                data.add8(1)
            })
        }
        var nodes: [[UInt8]] = []
        nodes.append(Writer.node(0x0B4) { data in data.add(identifier) })
        nodes.append(Writer.node(0x022))
        for (index, guid) in table.enumerated() {
            nodes.append(Writer.node(0x024) { data in
                data.add32(UInt32(index))
                data.add(guid)
            })
        }
        nodes.append(Writer.node(0x028))
        nodes.append(contentsOf: declarations)
        nodes.append(Writer.node(0x0B8))
        return writeList(nodes)
    }

    /// `{A-B-C-D-E}`, the text a GUID has in a declaration of a file.
    static func text(of guid: OneNoteGUID) -> String {
        var data = LittleEndianBytes()
        data.add(guid)
        let order = [3, 2, 1, 0, 5, 4, 7, 6, 8, 9, 10, 11, 12, 13, 14, 15]
        var text = "{"
        for (index, place) in order.enumerated() {
            if [4, 6, 8, 10].contains(index) { text += "-" }
            let byte = data.bytes[place]
            if byte < 16 { text += "0" }
            text += String(byte, radix: 16, uppercase: true)
        }
        return text + "}"
    }

    /// A FileDataStoreObject (2.6.13).
    static func storedFile(_ file: [UInt8]) -> [UInt8] {
        var data = LittleEndianBytes()
        data.add(guid("{BDE316E7-2665-4511-A4C4-8D4D0B7A9EAC}"))
        data.add64(UInt64(file.count))
        data.add32(0)
        data.add64(0)
        data.add(file)
        // The data and its padding are a multiple of eight, not what is before them.
        while (data.bytes.count - 36) % 8 != 0 { data.add8(0) }
        data.add(guid("{71FBA722-0F79-4A0B-BB13-899256426B24}"))
        return data.bytes
    }
}

extension OneNoteTestSpace {
    /// The name of the revision at `index`.
    fileprivate static func revision(_ index: Int, of space: OneNoteTestSpace) -> OneNoteIdentifier {
        OneNoteIdentifier(guid: space.identifier.guid ^ guid("{0A0A0A0A-0000-0000-0000-000000000000}"), number: UInt32(index + 1))
    }

    /// The name of the group of objects of a revision.
    fileprivate static func group(of revision: OneNoteIdentifier) -> OneNoteIdentifier {
        OneNoteIdentifier(guid: revision.guid ^ guid("{00000000-0B0B-0000-0000-000000000000}"), number: revision.number)
    }
}

// MARK: - The form of a download

/// Writes a section as a package of data elements.
struct OneNotePackageWriter {
    private var elements = LittleEndianBytes()
    private var elementCount: UInt32 = 0
    private static let elementGUID = guid("{A0B0C0D0-1111-2222-3333-444455556666}")
    static let defaultContext = OneNoteIdentifier(guid: guid("{84DEFAB9-AAA3-4A0D-A3A8-520C77AC7073}"), number: 1)
    static let sectionSchema = guid("{1F937CB4-B26F-445F-B9F8-17E20160E461}")
    static let tableOfContentsSchema = guid("{E4DBFD38-E5C7-408B-A8A1-0E7B421E1F5F}")

    init() {}

    // MARK: The packed numbers and identifiers (MS-FSSHTTPB 2.2.1.1 to 2.2.1.11)

    static func compact(_ number: UInt64) -> [UInt8] {
        if number == 0 { return [0] }
        var data = LittleEndianBytes()
        for size in 1...7 {
            let limit = UInt64(1) << UInt64(7 * size)
            guard number < limit else { continue }
            let mark = UInt64(1) << UInt64(size - 1)
            let value = number << UInt64(size)
            data.add(value | mark, count: size)
            return data.bytes
        }
        data.add8(0x80)
        data.add64(number)
        return data.bytes
    }

    static func packed(_ identifier: OneNoteIdentifier) -> [UInt8] {
        if identifier.isNull { return [0] }
        var data = LittleEndianBytes()
        let number = UInt64(identifier.number)
        switch number {
        case 0..<32: data.add(number << 3 | 4, count: 1)
        case 32..<1_024: data.add(number << 6 | 32, count: 2)
        case 1_024..<131_072: data.add(number << 7 | 64, count: 3)
        default:
            data.add8(128)
            data.add(number, count: 4)
        }
        data.add(identifier.guid)
        return data.bytes
    }

    static func packed(_ identifiers: [OneNoteIdentifier]) -> [UInt8] {
        var bytes = compact(UInt64(identifiers.count))
        for identifier in identifiers { bytes.append(contentsOf: packed(identifier)) }
        return bytes
    }

    /// The cells of object spaces in the default context, then those of contexts of the object space itself.
    static func packedCells(_ spaces: [OneNoteIdentifier], contexts: [OneNoteIdentifier], of own: OneNoteIdentifier) -> [UInt8] {
        var bytes = compact(UInt64(spaces.count + contexts.count))
        for space in spaces {
            bytes.append(contentsOf: packed(defaultContext))
            bytes.append(contentsOf: packed(space))
        }
        for context in contexts {
            bytes.append(contentsOf: packed(context))
            bytes.append(contentsOf: packed(own))
        }
        return bytes
    }

    private static let serialNumber: [UInt8] = [0x80] + [UInt8](repeating: 7, count: 24)

    // MARK: Stream objects (2.2.1.5)

    /// The start of a stream object, in 16 bits where its kind and length fit and it is not `isLong`.
    static func start(_ kind: UInt32, count: Int, isCompound: Bool = false, isLong: Bool = false) -> [UInt8] {
        var data = LittleEndianBytes()
        var header: UInt32 = kind << 3
        if isCompound { header |= 4 }
        if kind < 64, count < 128, !isLong {
            header |= UInt32(count) << 9
            data.add16(Int(header))
            return data.bytes
        }
        header |= 2
        header |= UInt32(min(count, 32_767)) << 17
        data.add32(header)
        if count >= 32_767 { data.add(compact(UInt64(count))) }
        return data.bytes
    }

    /// The end of one, in 8 bits where its kind fits.
    static func end(_ kind: Int) -> [UInt8] {
        var data = LittleEndianBytes()
        if kind < 64 { data.add8(kind << 2 | 1) } else { data.add16(kind << 2 | 3) }
        return data.bytes
    }

    static func object(_ kind: UInt32, _ parts: [UInt8]...) -> [UInt8] {
        var content: [UInt8] = []
        for part in parts { content.append(contentsOf: part) }
        var bytes = start(kind, count: content.count)
        bytes.append(contentsOf: content)
        return bytes
    }

    /// Adds a data element of `kind` and gives its identifier.
    @discardableResult
    private mutating func addElement(_ kind: UInt64, identifier: OneNoteIdentifier? = nil, _ objects: [UInt8]) -> OneNoteIdentifier {
        elementCount += 1
        let own = identifier ?? OneNoteIdentifier(guid: OneNotePackageWriter.elementGUID, number: elementCount)
        var content = OneNotePackageWriter.packed(own)
        content.append(contentsOf: OneNotePackageWriter.serialNumber)
        content.append(contentsOf: OneNotePackageWriter.compact(kind))
        elements.add(OneNotePackageWriter.start(0x01, count: content.count, isCompound: true))
        elements.add(content)
        elements.add(objects)
        elements.add(OneNotePackageWriter.end(0x01))
        return own
    }

    // MARK: The section (MS-ONESTORE 2.7 and 2.8)

    /// The bytes of `section`, whose first space is the section itself.
    static func bytes(_ section: [OneNoteTestSpace], schema: OneNoteGUID = sectionSchema) -> [UInt8] {
        var writer = OneNotePackageWriter()
        var index: [UInt8] = []
        for space in section { index.append(contentsOf: writer.addSpace(space)) }
        var manifest = LittleEndianBytes()
        manifest.add(start(0x0C, count: 16))
        manifest.add(schema)
        let headerRoot = OneNoteIdentifier(guid: guid("{1A5A319C-C26B-41AA-B9C5-9BD8C44E07D4}"), number: 1)
        let headerCell = OneNoteIdentifier(guid: guid("{111E4CF3-7FEF-4087-AF6A-B9544ACD334D}"), number: 1)
        manifest.add(object(0x07, packed(headerRoot), packed(defaultContext), packed(headerCell)))
        let dataRoot = OneNoteIdentifier(guid: defaultContext.guid, number: 2)
        manifest.add(object(0x07, packed(dataRoot), packed(defaultContext), packed(section[0].identifier)))
        let manifestElement = writer.addElement(2, manifest.bytes)
        index.append(contentsOf: object(0x11, packed(manifestElement), serialNumber))
        let indexElement = writer.addElement(1, index)
        return package(index: indexElement, schema: schema, elements: writer.elements.bytes)
    }

    /// The packaging structure (2.8.1) around data elements.
    static func package(index: OneNoteIdentifier, schema: OneNoteGUID = sectionSchema, elements: [UInt8]) -> [UInt8] {
        var file = LittleEndianBytes()
        file.add(guid("{7B5C52E4-D88C-4DA7-AEB1-5378D02996D3}"))
        file.add(guid("{11111111-2222-3333-4444-555555555555}"))
        file.add(OneNoteGUID.zero)
        file.add(guid("{638DE92F-A6D4-4BC1-9A36-B3FC2511A5B7}"))
        file.add32(0)
        let identifier = packed(index)
        file.add(start(0x7A, count: identifier.count + 16, isCompound: true, isLong: true))
        file.add(identifier)
        file.add(schema)
        file.add(start(0x15, count: 1, isCompound: true))
        file.add8(0)
        file.add(elements)
        file.add(end(0x15))
        file.add(end(0x7A))
        return file.bytes
    }

    /// Adds the elements of an object space and gives its lines of the storage index.
    private mutating func addSpace(_ space: OneNoteTestSpace) -> [UInt8] {
        typealias Writer = OneNotePackageWriter
        var index: [UInt8] = []
        var before = OneNoteIdentifier.null
        for (place, objects) in space.revisions.enumerated() {
            let revision = OneNoteTestSpace.revision(place, of: space)
            let group = OneNoteTestSpace.group(of: revision)
            addGroup(objects, identifier: group, of: space.identifier)
            var manifest = Writer.object(0x1A, Writer.packed(revision), Writer.packed(before))
            for root in space.roots {
                let role = OneNoteIdentifier(guid: guid("{4A3717F8-1C14-49E7-9526-81D942DE1741}"), number: root.role)
                manifest.append(contentsOf: Writer.object(0x0A, Writer.packed(role), Writer.packed(root.object)))
            }
            manifest.append(contentsOf: Writer.object(0x19, Writer.packed(group)))
            if space.isEncrypted {
                // The group that holds the data of the encryption (2.7.7).
                let mask = guid("{0FE4F06F-BB18-4F79-B3D6-BC157D533D23}")
                let encryption = OneNoteIdentifier(guid: revision.guid ^ mask, number: revision.number)
                manifest.append(contentsOf: Writer.object(0x19, Writer.packed(encryption)))
            }
            let element = addElement(4, manifest)
            index.append(contentsOf: Writer.object(0x0D, Writer.packed(revision), Writer.packed(element), Writer.serialNumber))
            before = revision
        }
        let cell = addElement(3, Writer.object(0x0B, Writer.packed(before)))
        index.append(contentsOf: Writer.object(0x0E, Writer.packed(Writer.defaultContext), Writer.packed(space.identifier), Writer.packed(cell), Writer.serialNumber))
        return index
    }

    private mutating func addGroup(_ objects: [OneNoteTestObject], identifier: OneNoteIdentifier, of space: OneNoteIdentifier) {
        typealias Writer = OneNotePackageWriter
        var declarations: [UInt8] = []
        var data: [UInt8] = []
        func add(_ object: OneNoteIdentifier, partition: UInt64, _ bytes: [UInt8], references: OneNoteTestPropertySet? = nil) {
            let objects = (references?.objects ?? []).filter { !$0.isNull }
            let spaces = (references?.spaces ?? []).filter { !$0.isNull }
            let contexts = references?.contexts ?? []
            var counts: [UInt8] = []
            for count in [partition, UInt64(bytes.count), UInt64(objects.count), UInt64(spaces.count + contexts.count)] {
                counts.append(contentsOf: Writer.compact(count))
            }
            declarations.append(contentsOf: Writer.object(0x18, Writer.packed(object), counts))
            let cells = Writer.packedCells(spaces, contexts: contexts, of: space)
            data.append(contentsOf: Writer.object(0x16, Writer.packed(objects), cells, Writer.compact(UInt64(bytes.count)), bytes))
        }
        for object in objects {
            // First what it is, then its properties, then a file (2.7.6).
            var kind = LittleEndianBytes()
            kind.add32(object.kind)
            add(object.identifier, partition: 4, kind.bytes)
            // The CompactIDs count for their order alone (2.7.8).
            var next: UInt32 = 0
            func compact(_ identifier: OneNoteIdentifier) -> UInt32 {
                next += 256
                return identifier.isNull ? 0 : next | 1
            }
            if let file = object.file {
                let set = OneNoteTestPropertySet([OneNoteTestProperty(0x3424, .text(".png"))])
                add(object.identifier, partition: 1, set.bytes(compact: compact))
                let blob = addElement(0x0A, Writer.object(0x02, file))
                // Partition 2, and no references.
                let counts: [UInt8] = [0x05, 0x00, 0x00]
                declarations.append(contentsOf: Writer.object(0x05, Writer.packed(object.identifier), Writer.packed(blob), counts))
                data.append(contentsOf: Writer.object(0x1C, [0, 0], Writer.packed(blob)))
            } else {
                let set = OneNoteTestPropertySet(object.properties)
                add(object.identifier, partition: 1, set.bytes(compact: compact), references: set)
            }
        }
        var group = Writer.start(0x1D, count: 0, isCompound: true)
        group.append(contentsOf: declarations)
        group.append(contentsOf: Writer.end(0x1D))
        group.append(contentsOf: Writer.start(0x1E, count: 0, isCompound: true))
        group.append(contentsOf: data)
        group.append(contentsOf: Writer.end(0x1E))
        addElement(5, identifier: identifier, group)
    }
}

/// The two forms a section has.
enum OneNoteTestForm: CaseIterable, Sendable, CustomStringConvertible {
    case store
    case package

    var description: String {
        self == .store ? "a file of a disk" : "a downloaded file"
    }

    func bytes(_ section: [OneNoteTestSpace]) -> [UInt8] {
        self == .store ? OneNoteStoreWriter.bytes(section) : OneNotePackageWriter.bytes(section)
    }
}
