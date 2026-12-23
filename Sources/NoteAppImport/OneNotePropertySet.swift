/**
 * File: OneNotePropertySet.swift
 * ------------------------------
 * Layer: Note apps
 * Description: The properties of an object of a OneNote section: their values, the objects they refer to, and the numbers
 *              by which the published format names objects and properties.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore

/// The kinds of objects that are read, by their JCID (MS-ONE 2.1.5 and 2.1.13).
enum OneNoteKind {
    static let section: UInt32 = 0x0006_0007
    static let pageSeries: UInt32 = 0x0006_0008
    static let page: UInt32 = 0x0006_000B
    static let outline: UInt32 = 0x0006_000C
    static let outlineElement: UInt32 = 0x0006_000D
    static let richText: UInt32 = 0x0006_000E
    static let image: UInt32 = 0x0006_0011
    static let numberList: UInt32 = 0x0006_0012
    static let outlineGroup: UInt32 = 0x0006_0019
    static let table: UInt32 = 0x0006_0022
    static let tableRow: UInt32 = 0x0006_0023
    static let tableCell: UInt32 = 0x0006_0024
    static let title: UInt32 = 0x0006_002C
    static let embeddedFile: UInt32 = 0x0006_0035
    static let pageManifest: UInt32 = 0x0006_0037

    /// The JCID's bit that marks an object whose data is a file (MS-ONESTORE 2.6.14).
    static func isFileData(_ kind: UInt32) -> Bool {
        kind & 0x0008_0000 != 0
    }
}

/// The properties that are read, by the lower 26 bits of their PropertyID (MS-ONE 2.1.12). The upper bits say how the
/// value is written, and are read from the file.
enum OneNoteProperty {
    static let bold: UInt32 = 0x1C04
    static let italic: UInt32 = 0x1C05
    static let underline: UInt32 = 0x1C06
    static let strikethrough: UInt32 = 0x1C07
    static let superscript: UInt32 = 0x1C08
    static let `subscript`: UInt32 = 0x1C09
    static let fontColor: UInt32 = 0x1C0C
    static let highlight: UInt32 = 0x1C0D
    static let offsetFromParentHorizontal: UInt32 = 0x1C14
    static let offsetFromParentVertical: UInt32 = 0x1C15
    static let numberListFormat: UInt32 = 0x1C1A
    static let contentChildNodes: UInt32 = 0x1C1F
    static let elementChildNodes: UInt32 = 0x1C20
    static let richEditTextUnicode: UInt32 = 0x1C22
    static let listNodes: UInt32 = 0x1C26
    static let notebookManagementEntityGuid: UInt32 = 0x1C30
    static let pictureContainer: UInt32 = 0x1C3F
    static let topologyCreationTimeStamp: UInt32 = 0x1C65
    static let isTitleTime: UInt32 = 0x1C87
    static let isTitleText: UInt32 = 0x1CB4
    static let isTitleDate: UInt32 = 0x1CB5
    static let listRestart: UInt32 = 0x1CB7
    static let cachedTitleString: UInt32 = 0x1CF3
    static let recordMedia: UInt32 = 0x1D24
    static let cachedTitleStringFromPage: UInt32 = 0x1D3C
    static let structureElementChildNodes: UInt32 = 0x1D5F
    static let childGraphSpaceElementNodes: UInt32 = 0x1D63
    static let author: UInt32 = 0x1D75
    static let lastModifiedTimeStamp: UInt32 = 0x1D77
    static let lastModifiedTime: UInt32 = 0x1D7A
    static let isConflictPage: UInt32 = 0x1D7C
    static let embeddedFileContainer: UInt32 = 0x1D9B
    static let embeddedFileName: UInt32 = 0x1D9C
    static let imageFilename: UInt32 = 0x1DD7
    static let isDeletedGraphSpaceContent: UInt32 = 0x1DE9
    static let pageLevel: UInt32 = 0x1DFF
    static let textRunIndex: UInt32 = 0x1E12
    static let textRunFormatting: UInt32 = 0x1E13
    static let hyperlink: UInt32 = 0x1E14
    static let hidden: UInt32 = 0x1E16
    static let hyperlinkProtected: UInt32 = 0x1E19
    static let hyperlinkUrl: UInt32 = 0x1E20
    static let textRunIsEmbeddedObject: UInt32 = 0x1E22
    static let imageAltText: UInt32 = 0x1E58
    static let mathFormatting: UInt32 = 0x3401
    static let paragraphStyle: UInt32 = 0x342C
    static let metaDataObjectsAboveGraphSpace: UInt32 = 0x3442
    static let paragraphStyleIdentifier: UInt32 = 0x345A
    static let hasVersionPages: UInt32 = 0x3462
    static let noteTagShape: UInt32 = 0x3464
    static let noteTagHighlightColor: UInt32 = 0x3465
    static let noteTagTextColor: UInt32 = 0x3466
    static let noteTagLabel: UInt32 = 0x3468
    static let taskTagDueDate: UInt32 = 0x346B
    static let noteTagCompleted: UInt32 = 0x346F
    static let actionItemType: UInt32 = 0x3463
    static let actionItemStatus: UInt32 = 0x3470
    static let paragraphAlignment: UInt32 = 0x3477
    static let noteTagDefinition: UInt32 = 0x3488
    static let noteTagStates: UInt32 = 0x3489
    static let textExtendedAscii: UInt32 = 0x3498
    static let sectionDisplayName: UInt32 = 0x349B
    static let webPictureContainer: UInt32 = 0x34C8
    // Those of an object that is a file, in a downloaded section (MS-ONESTORE 2.7.6).
    static let fileDataObjectExtension: UInt32 = 0x3424
}

/// The value of a property.
enum OneNoteValue: Equatable, Sendable {
    /// A property that is only there.
    case nothing
    case flag(Bool)
    /// A number of one, two, four or eight bytes.
    case number(UInt64)
    case data([UInt8])
    case objects([OneNoteIdentifier])
    case spaces([OneNoteIdentifier])
    /// How many contexts it refers to. They lead to earlier versions of a page, which are not read.
    case contexts(Int)
    case sets([OneNotePropertySet])
}

/// The properties of an object.
struct OneNotePropertySet: Equatable, Sendable {
    fileprivate(set) var values: [UInt32: OneNoteValue] = [:]

    init(_ values: [UInt32: OneNoteValue] = [:]) {
        self.values = values
    }

    /// The value of a yes or no. One written as data counts as yes when a byte of it is not zero: MS-ONE gives
    /// `IsDeletedGraphSpaceContent` such a number in 2.1.12 and calls it a Boolean in 2.3.73.
    func flag(_ property: UInt32) -> Bool? {
        switch values[property] {
        case .flag(let value): return value
        case .number(let value): return value != 0
        case .data(let bytes): return bytes.contains { $0 != 0 }
        default: return nil
        }
    }

    func number(_ property: UInt32) -> UInt64? {
        if case .number(let value) = values[property] { return value }
        return nil
    }

    /// A number with a fraction, 0 when it is none that can be compared.
    func distance(_ property: UInt32) -> Float {
        guard let value = number(property) else { return 0 }
        let distance = Float(bitPattern: UInt32(truncatingIfNeeded: value))
        return distance.isFinite ? distance : 0
    }

    func data(_ property: UInt32) -> [UInt8]? {
        if case .data(let bytes) = values[property] { return bytes }
        return nil
    }

    /// The text of a property of UTF-16, without the zero that ends it. `nil` when it is not there or empty.
    func text(_ property: UInt32) -> String? {
        guard let bytes = data(property) else { return nil }
        let text = OneNoteText.utf16(bytes)
        return text.isEmpty ? nil : text
    }

    func guid(_ property: UInt32) -> OneNoteGUID? {
        guard let bytes = data(property), bytes.count >= 16 else { return nil }
        var reader = OneNoteByteReader(bytes)
        return try? reader.guid()
    }

    /// The objects a property refers to, without the references that are null.
    func objects(_ property: UInt32) -> [OneNoteIdentifier] {
        if case .objects(let identifiers) = values[property] { return identifiers.filter { !$0.isNull } }
        return []
    }

    /// The objects a property refers to, the null ones in their places.
    func objectsInPlace(_ property: UInt32) -> [OneNoteIdentifier] {
        if case .objects(let identifiers) = values[property] { return identifiers }
        return []
    }

    func spaces(_ property: UInt32) -> [OneNoteIdentifier] {
        if case .spaces(let identifiers) = values[property] { return identifiers.filter { !$0.isNull } }
        return []
    }

    func sets(_ property: UInt32) -> [OneNotePropertySet] {
        if case .sets(let sets) = values[property] { return sets }
        return []
    }
}

/// The three lists of references before an object's properties, and the properties (ObjectSpaceObjectPropSet, MS-ONESTORE
/// 2.6.1). A reference is a CompactID: a number, and the place of a GUID in a table.
struct OneNoteObjectData {
    /// Turns the references of a list into the identifiers they stand for.
    typealias Resolver = (_ references: [UInt32]) throws -> [OneNoteIdentifier]

    private var objects: [OneNoteIdentifier] = []
    private var spaces: [OneNoteIdentifier] = []
    private var contextCount = 0
    private var nextObject = 0
    private var nextSpace = 0
    private var nextContext = 0

    /// How deep property sets are followed into each other. MS-ONE has them one inside another.
    private static let maximumDepth = 8

    /// The properties in `bytes`, their references resolved by the two functions.
    static func properties(in bytes: [UInt8], objects: Resolver, spaces: Resolver) throws -> OneNotePropertySet {
        var reader = OneNoteByteReader(bytes)
        var data = OneNoteObjectData()
        func references(_ header: UInt32) throws -> [UInt32] {
            let count = Int(header & 0xFF_FFFF)
            guard count <= reader.left / 4 else { throw OneNoteByteReader.endsEarly }
            var references: [UInt32] = []
            references.reserveCapacity(count)
            for _ in 0..<count { references.append(try reader.uint32()) }
            return references
        }
        // The upper bits of a list's header say which lists follow it (2.6.5).
        let header = try reader.uint32()
        data.objects = try objects(try references(header))
        if header & 0x8000_0000 == 0 {
            let header = try reader.uint32()
            data.spaces = try spaces(try references(header))
            if header & 0x4000_0000 != 0 { data.contextCount = try references(try reader.uint32()).count }
        }
        return try data.set(from: &reader, depth: 0)
    }

    private mutating func set(from reader: inout OneNoteByteReader, depth: Int) throws -> OneNotePropertySet {
        guard depth < OneNoteObjectData.maximumDepth else { throw ReportedError("its properties lie too deep inside each other") }
        let count = Int(try reader.uint16())
        var identifiers = try reader.part(count * 4)
        var set = OneNotePropertySet()
        for _ in 0..<count {
            let identifier = try identifiers.uint32()
            let value = try value(ofType: identifier >> 26 & 0x1F, flag: identifier >> 31 == 1, from: &reader, depth: depth)
            let property = identifier & 0x3FF_FFFF
            if set.values[property] == nil { set.values[property] = value }
        }
        return set
    }

    /// The value of a property of one of the types of 2.6.6.
    private mutating func value(ofType type: UInt32, flag: Bool, from reader: inout OneNoteByteReader, depth: Int) throws -> OneNoteValue {
        switch type {
        case 0x1: return .nothing
        case 0x2: return .flag(flag)
        case 0x3, 0x4, 0x5, 0x6: return .number(try reader.number(ofByteCount: 1 << Int(type - 3)))
        case 0x7: return .data(try reader.bytes(Int(try reader.uint32())))
        case 0x8: return .objects(try take(1, of: objects, next: &nextObject))
        case 0x9: return .objects(try take(Int(try reader.uint32()), of: objects, next: &nextObject))
        case 0xA: return .spaces(try take(1, of: spaces, next: &nextSpace))
        case 0xB: return .spaces(try take(Int(try reader.uint32()), of: spaces, next: &nextSpace))
        case 0xC, 0xD:
            let count = type == 0xC ? 1 : Int(try reader.uint32())
            guard count <= contextCount - nextContext else { throw OneNoteObjectData.missingReference }
            nextContext += count
            return .contexts(count)
        case 0x10:
            let count = Int(try reader.uint32())
            guard count > 0 else { return .sets([]) }
            guard try reader.uint32() >> 26 & 0x1F == 0x11 else { throw ReportedError("a list of its properties is of an unknown kind") }
            guard count <= reader.left / 2 else { throw OneNoteByteReader.endsEarly }
            var sets: [OneNotePropertySet] = []
            for _ in 0..<count { sets.append(try set(from: &reader, depth: depth + 1)) }
            return .sets(sets)
        case 0x11: return .sets([try set(from: &reader, depth: depth + 1)])
        // Without its type's size, nothing after it can be read.
        default: throw ReportedError("a property of it is of an unknown type (\(type))")
        }
    }

    private static let missingReference = ReportedError("a property refers to an object that is not listed")

    private func take(_ count: Int, of identifiers: [OneNoteIdentifier], next: inout Int) throws -> [OneNoteIdentifier] {
        guard count <= identifiers.count - next else { throw OneNoteObjectData.missingReference }
        defer { next += count }
        return Array(identifiers[next..<(next + count)])
    }
}

/// The texts of a section.
enum OneNoteText {
    /// Text of UTF-16, the lower byte first, up to the first zero.
    static func utf16(_ bytes: [UInt8]) -> String {
        String(decoding: units(utf16: bytes).prefix(while: { $0 != 0 }), as: UTF16.self)
    }

    static func units(utf16 bytes: [UInt8]) -> [UInt16] {
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count / 2)
        for index in stride(from: 0, to: bytes.count - 1, by: 2) { units.append(UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8) }
        return units
    }

    /// The characters Windows-1252 has for the bytes 0x80 to 0x9F.
    private static let windows1252: [UInt16] = [
        0x20AC, 0x81, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x8D, 0x017D, 0x8F,
        0x90, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x9D, 0x017E, 0x0178,
    ]

    /// Text of one byte for each character. MS-ONE 2.2.89 calls it "extended ASCII" and names no code page: it is read as
    /// Windows-1252, the one of Western Windows.
    static func units(extendedASCII bytes: [UInt8]) -> [UInt16] {
        bytes.map { (0x80...0x9F).contains($0) ? windows1252[Int($0) - 0x80] : UInt16($0) }
    }
}
