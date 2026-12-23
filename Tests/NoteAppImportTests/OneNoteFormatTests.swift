/**
 * File: OneNoteFormatTests.swift
 * ------------------------------
 * Layer: Tests
 * Description: The two forms of a OneNote section, checked against the byte tables and worked examples of the published
 *              documents (their sections are named at each test), the reader of the app and the writer of the tests both.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore
@testable import NoteAppImport
import Testing

/// The parts of the revision store whose bytes MS-ONESTORE 3.1 to 3.4 gives, field by field, each at its place.
private enum OneNoteExampleStore {
    static let fragmentStart: UInt64 = 11_841_787_174_971_765_956
    static let fragmentEnd: UInt64 = 10_070_635_646_201_084_491
    static let objectGUID = guid("{9A416C35-236A-49A1-91FE-BD73076400A4}")
    static let pageRecordGUID = guid("{63230A2C-F51E-01AC-217F-603847815F77}")
    static let revision = OneNoteIdentifier(guid: guid("{082ED24F-9AA5-4DB8-875D-3E1FEE0AD4F4}"), number: 1)
    static let group = OneNoteIdentifier(guid: guid("{2A83AE62-6754-4383-8E2B-4033FF3CFBA1}"), number: 1)
    static let section = OneNoteExampleSection.sectionSpace
    static let page = OneNoteExampleSection.pageSpace

    /// 3.1, up to the fields nothing reads.
    static var header: [UInt8] {
        var data = LittleEndianBytes()
        data.add(guid("{7B5C52E4-D88C-4DA7-AEB1-5378D02996D3}"))
        data.add(guid("{8DFAB807-A83A-4AC0-9393-E1DD0691CFB8}"))
        data.add(OneNoteGUID.zero)
        data.add(guid("{109ADD3F-911B-49F5-A5D0-1791EDC8AED8}"))
        for _ in 0..<4 { data.add32(42) }
        data.add64(0)
        data.add32(0xFFFF_FFFF)
        data.add32(0)
        data.add32(15)
        data.add32(0)
        data.add64(0)
        data.add32(0xFFFF_FFFF)
        data.add32(0)
        data.add32(0)
        data.add32(0)
        data.add(guid("{E2FA6D4F-08F1-4E6B-B156-0EDFB16FB083}"))
        data.add32(0xCEBE_8422)
        data.add64(0x12A8)
        data.add32(0x400)
        data.add64(0x800)
        data.add32(0x400)
        data.add64(0x400)
        data.add32(0x400)
        data.add64(18_446_744_073_709_551_615)
        data.add32(0)
        data.add64(0x3190)
        data.add64(0)
        data.add(guid("{A9E957F9-A065-4E7D-AFB3-96B7311504DF}"))
        data.add64(15)
        data.add(guid("{A8EE13E0-7E37-46D4-BA83-AB3248782D16}"))
        data.add32(0)
        data.add64(0)
        data.add32(0)
        data.add64(0)
        data.add32(0)
        for _ in 0..<4 { data.add32(0x0FA1_29B4) }
        return data.bytes
    }

    private static func fragment(_ list: UInt32, size: Int, _ nodes: (inout LittleEndianBytes) -> Void) -> [UInt8] {
        var data = LittleEndianBytes()
        data.add64(fragmentStart)
        data.add32(list)
        data.add32(0)
        nodes(&data)
        while data.bytes.count < size - 20 { data.add8(0) }
        data.add64(.max)
        data.add32(0)
        data.add64(fragmentEnd)
        return data.bytes
    }

    /// 3.2, the headers put together from their fields.
    static var rootList: [UInt8] {
        fragment(0x10, size: 0x400) { data in
            data.add32(0x9500_6C08)
            data.add16(0x0180)
            data.add8(0x24)
            data.add(section)
            data.add32(0x8080_6004)
            data.add(section)
            data.add32(0x9500_6C08)
            data.add16(0x020D)
            data.add8(0x24)
            data.add(page)
            data.add32(0x9500_1C90)
            data.add16(0x0509)
            data.add8(0x24)
        }
    }

    /// 3.3, the first table.
    static var spaceList: [UInt8] {
        fragment(0x11, size: 0x120) { data in
            data.add32(0x0880_600C)
            data.add(section)
            data.add32(0x9500_1C10)
            data.add16(0x01A4)
            data.add8(0x24)
        }
    }

    /// 3.3, the second table.
    static var revisionList: [UInt8] {
        fragment(0x12, size: 0x120) { data in
            data.add32(0x8080_7014)
            data.add(section)
            data.add32(0)
            data.add32(0x8080_C81E)
            data.add(revision)
            data.add(OneNoteIdentifier.null)
            data.add32(1)
            data.add16(0)
            data.add32(0x9500_6CB0)
            data.add16(0x01E9)
            data.add8(0x24)
            data.add(group)
            data.add32(0x8080_705A)
            data.add(OneNoteIdentifier(guid: objectGUID, number: 11))
            data.add32(2)
            data.add32(0x8080_705A)
            data.add(OneNoteIdentifier(guid: objectGUID, number: 10))
            data.add32(1)
            data.add32(0x8080_101C)
        }
    }

    /// 3.4.
    static var groupList: [UInt8] {
        fragment(0x13, size: 0x120) { data in
            data.add32(0x8080_60B4)
            data.add(group)
            data.add32(0x8080_1022)
            for (index, entry) in [pageRecordGUID, page.guid, objectGUID].enumerated() {
                data.add32(0x8080_6024)
                data.add32(UInt32(index))
                data.add(entry)
            }
            data.add32(0x8080_1028)
            data.add32(0x8080_608C)
            data.add(OneNoteIdentifier(guid: guid("{7257E098-D9C8-4F9F-9EE1-E41D6AEF9D46}"), number: 1))
            func declare(at place: Int, count: Int, number: Int, table: Int, kind: UInt32, flags: Int) {
                data.add32(0x8D00_44A4)
                data.add16(place)
                data.add8(count)
                data.add8(number)
                data.add(UInt64(table), count: 3)
                data.add32(kind)
                data.add8(flags)
                data.add8(1)
            }
            declare(at: 0x01E5, count: 0x04, number: 11, table: 2, kind: 0x0002_0031, flags: 0)
            declare(at: 0x01DE, count: 0x07, number: 10, table: 2, kind: 0x0006_0007, flags: 1)
            declare(at: 0x01D1, count: 0x0D, number: 1, table: 0, kind: 0x0002_0030, flags: 0)
            declare(at: 0x01C8, count: 0x09, number: 12, table: 2, kind: 0x0006_0008, flags: 3)
            data.add32(0x8080_10B8)
        }
    }

    private static func compact(_ identifier: OneNoteIdentifier) -> UInt32 {
        switch identifier.guid {
        case pageRecordGUID: return identifier.number
        case page.guid: return 0x100 | identifier.number
        case objectGUID: return 0x200 | identifier.number
        default: return 0
        }
    }

    /// The four property sets, with the properties MS-ONE gives such objects. The example gives their sizes and places alone.
    static var propertySets: [(place: Int, size: Int, bytes: [UInt8])] {
        let entity = OneNoteTestProperty(OneNoteProperty.notebookManagementEntityGuid, .guid(guid("{EC4D3F13-7AC6-4040-BDB4-9CA9A28A2BF1}")))
        let created = OneNoteTestProperty(OneNoteProperty.topologyCreationTimeStamp, .long(OneNoteTestTime.noon))
        let series = OneNoteIdentifier(guid: objectGUID, number: 12), record = OneNoteIdentifier(guid: pageRecordGUID, number: 1)
        // The versions of the format that may read and write the section, and its color.
        let sectionRecord = [OneNoteTestProperty(0x1D82, .integer(0x28)), OneNoteTestProperty(1, .integer(0x28)), OneNoteTestProperty(2, .integer(0xFF))]
        let sectionNode = [entity, OneNoteTestProperty(OneNoteProperty.elementChildNodes, .objects([series])), created]
        let pageRecord = [entity, OneNoteTestProperty(OneNoteProperty.cachedTitleString, .text("Notes on examples")), OneNoteTestProperty(0x1D82, .integer(0x28)),
                          OneNoteTestProperty(1, .integer(0x28)), created]
        let seriesNode = [entity, OneNoteTestProperty(OneNoteProperty.childGraphSpaceElementNodes, .spaces([page])), created,
                          OneNoteTestProperty(OneNoteProperty.metaDataObjectsAboveGraphSpace, .objects([record]))]
        return [
            (0x01E5 * 8, 0x04 * 8, OneNoteTestPropertySet(sectionRecord).bytes(compact: compact)),
            (0x01DE * 8, 0x07 * 8, OneNoteTestPropertySet(sectionNode).bytes(compact: compact)),
            (0x01D1 * 8, 0x0D * 8, OneNoteTestPropertySet(pageRecord).bytes(compact: compact)),
            (0x01C8 * 8, 0x09 * 8, OneNoteTestPropertySet(seriesNode).bytes(compact: compact)),
        ]
    }

    /// The log of fifteen transactions, and what a sixteenth had begun. The example gives its place, its size and that number.
    static var log: [UInt8] {
        var data = LittleEndianBytes()
        for transaction in 1...16 {
            let lists: [(list: UInt32, count: UInt32)] = transaction == 16 ? [(0x10, 900)] : [(0x10, 4), (0x11, 2), (0x12, 6), (0x13, 12), (0x14, 0)]
            for (list, count) in lists {
                data.add32(list)
                data.add32(count)
            }
            guard transaction < 16 else { break }
            data.add32(1)
            data.add32(0)
        }
        while data.bytes.count < 0x400 - 12 { data.add8(0) }
        data.add64(.max)
        data.add32(0)
        return data.bytes
    }

    /// The whole file, but for the page, which the example leaves out.
    static var file: [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 0x3190)
        func place(_ part: [UInt8], at offset: Int) { bytes.replaceSubrange(offset..<(offset + part.count), with: part) }
        place(header, at: 0)
        place(rootList, at: 0x400)
        place(log, at: 0x800)
        place(spaceList, at: 0xC00)
        place(revisionList, at: 0xD20)
        place(groupList, at: 0xF48)
        place(fragment(0x14, size: 0x120) { _ in }, at: 0x2848)
        for set in propertySets { place(set.bytes, at: set.place) }
        return bytes
    }
}

@Suite("OneNote sections as a disk holds them (MS-ONESTORE)")
struct OneNoteRevisionStoreTests {
    private typealias Example = OneNoteExampleStore
    private typealias Writer = OneNoteStoreWriter

    @Test("The file of the example in 3.1 to 3.4 opens, and gives the four objects of its section")
    func example() async throws {
        var file = try await OneNoteSectionFile.open(MemoryRandomAccessSource(Example.file))
        #expect(file.rootSpace == Example.section)
        let space = try #require(try await file.objectSpace(Example.section))
        #expect(file.problems == [])
        let node = OneNoteIdentifier(guid: Example.objectGUID, number: 10), record = OneNoteIdentifier(guid: Example.objectGUID, number: 11)
        let series = OneNoteIdentifier(guid: Example.objectGUID, number: 12), pageRecord = OneNoteIdentifier(guid: Example.pageRecordGUID, number: 1)
        #expect(space.roots == [1: node, 2: record])
        #expect(space.objects.mapValues { $0.kind } == [node: 0x0006_0007, record: 0x0002_0031, series: 0x0006_0008, pageRecord: 0x0002_0030])
        let section = try await file.properties(of: try #require(space.objects[node]), in: space)
        #expect(section.objects(OneNoteProperty.elementChildNodes) == [series])
        let pages = try await file.properties(of: try #require(space.objects[series]), in: space)
        #expect(pages.spaces(OneNoteProperty.childGraphSpaceElementNodes) == [Example.page])
        #expect(pages.objects(OneNoteProperty.metaDataObjectsAboveGraphSpace) == [pageRecord])
        let title = try await file.properties(of: try #require(space.objects[pageRecord]), in: space).text(OneNoteProperty.cachedTitleString)
        #expect(title == "Notes on examples")
    }

    @Test("The tests' writer makes the header of 3.1, the lists of 3.2 to 3.4 and property sets of their sizes")
    func writerAgainstExample() {
        // The header, but for the GUIDs of one file and what nothing reads.
        let header = Writer.header(root: OneNoteTestPlace(offset: 0x400, count: 0x400), log: OneNoteTestPlace(offset: 0x800, count: 0x400), transactionCount: 15, length: 0x3190)
        for range in [0x00..<0x10, 0x20..<0x54, 0x58..<0x80, 0xA0..<0xCC] { #expect(header[range] == Example.header[range], "\(range)") }

        let first = Writer.node(0x008, reference: OneNoteTestPlace(offset: 0xC00, count: 0x120), base: 2) { data in data.add(Example.section) }
        let root = Writer.node(0x004) { data in data.add(Example.section) }
        let second = Writer.node(0x008, reference: OneNoteTestPlace(offset: 0x1068, count: 0x120), base: 2) { data in data.add(Example.page) }
        let files = Writer.node(0x090, reference: OneNoteTestPlace(offset: 0x2848, count: 0x120), base: 2)
        #expect(Writer.fragment(list: 0x10, sequence: 0, nodes: [first, root, second, files], next: nil, size: 0x400) == Example.rootList)

        var revision: [[UInt8]] = []
        revision.append(Writer.node(0x014) { data in
            data.add(Example.section)
            data.add32(0)
        })
        revision.append(Writer.node(0x01E) { data in
            data.add(Example.revision)
            data.add(OneNoteIdentifier.null)
            data.add32(1)
            data.add16(0)
        })
        revision.append(Writer.node(0x0B0, reference: OneNoteTestPlace(offset: 0xF48, count: 0x120), base: 2) { data in data.add(Example.group) })
        for (number, role) in [(11, 2), (10, 1)] as [(UInt32, UInt32)] {
            revision.append(Writer.node(0x05A) { data in
                data.add(OneNoteIdentifier(guid: Example.objectGUID, number: number))
                data.add32(role)
            })
        }
        revision.append(Writer.node(0x01C))
        #expect(Writer.fragment(list: 0x12, sequence: 0, nodes: revision, next: nil, size: 0x120) == Example.revisionList)

        let declaration = Writer.node(0x0A4, reference: OneNoteTestPlace(offset: 0x01E5 * 8, count: 0x20), base: 1) { data in
            data.add32(0x20B)
            data.add32(0x0002_0031)
            data.add8(0)
            data.add8(1)
        }
        let start = 0xFD8 - 0xF48
        #expect(declaration[...] == Example.groupList[start..<(start + 0x11)])
        for set in Example.propertySets { #expect(set.bytes.count == set.size) }
    }

    @Test("Lists in many fragments, with nodes that end them, with what was never finished, counted either way (2.3.3 and 2.4.1)")
    func fragments() async throws {
        let section = [OneNoteExampleSection.section, OneNoteExampleSection.page]
        // A node of a list nothing should read, one of an unknown kind, and one that has no end.
        let unfinished: [[[UInt8]]] = [[], [Writer.node(0x3AB) { data in data.add32(1) }], [[0x08, 0xFC, 0xFF, 0xFF]]]
        for nodesPerFragment in [1, 2, 3, 7] {
            for nodes in unfinished {
                for countsTerminators in [false, true] {
                    let bytes = Writer.bytes(section, nodesPerFragment: nodesPerFragment, unfinishedNodes: nodes, countsTerminators: countsTerminators)
                    try await importing(tree([(path: "S.one", bytes: bytes)])) { vault, result throws in
                        #expect(try vault.text("Import/S/Page Title.md").contains("Text **with** formatting"), "\(nodesPerFragment) \(countsTerminators)")
                        #expect(!result.reports("shorter than its log"))
                    }
                }
            }
        }
    }

    @Test("The references of nodes in every size (2.2.4.2)")
    func references() throws {
        let cases: [(offsetFormat: UInt32, countFormat: UInt32, bytes: String, offset: UInt64, count: UInt64)] = [
            (0, 0, "00 10 00 00 00 00 00 00 20 00 00 00", 0x1000, 0x20),
            (1, 1, "00 10 00 00 20 00 00 00 00 00 00 00", 0x1000, 0x20),
            (2, 2, "80 01 24", 0xC00, 0x120),
            (3, 3, "80 01 00 00 24 00", 0xC00, 0x120),
        ]
        for test in cases {
            var reader = OneNoteByteReader(hexadecimalBytes(test.bytes))
            let range = try OneNoteFileNodeList.reference(from: &reader, offsetFormat: test.offsetFormat, countFormat: test.countFormat)
            #expect(range == OneNoteRange(offset: test.offset, count: test.count))
            #expect(reader.left == 0)
        }
        // fcrNil: every bit of the offset set, no size. And zeros, which refer to nothing either.
        for bytes in ["FF FF 00", "00 00 00"] {
            var reader = OneNoteByteReader(hexadecimalBytes(bytes))
            #expect(try OneNoteFileNodeList.reference(from: &reader, offsetFormat: 2, countFormat: 2) == nil)
        }
        var largest = OneNoteByteReader(hexadecimalBytes("FF FF FF FF FF FF FF FF FE FF FF FF"))
        #expect(try OneNoteFileNodeList.reference(from: &largest, offsetFormat: 0, countFormat: 0)?.end == nil)
    }

    @Test("Values of every type (2.6.6), sets inside sets, and the three lists of references (2.6.1)")
    func propertyTypes() throws {
        func own(_ number: UInt32) -> OneNoteIdentifier { OneNoteIdentifier(guid: Example.objectGUID, number: number) }
        let inner = [OneNoteTestProperty(20, .object(own(5))), OneNoteTestProperty(21, .set([OneNoteTestProperty(22, .short(7))]))]
        let written = OneNoteTestPropertySet([
            OneNoteTestProperty(1, .nothing), OneNoteTestProperty(2, .flag(true)), OneNoteTestProperty(3, .flag(false)), OneNoteTestProperty(4, .byte(200)),
            OneNoteTestProperty(5, .short(60_000)), OneNoteTestProperty(6, .integer(4_000_000_000)), OneNoteTestProperty(7, .long(.max)),
            OneNoteTestProperty(8, .data([1, 2, 3])), OneNoteTestProperty(9, .object(own(1))), OneNoteTestProperty(10, .objects([own(2), .null, own(3)])),
            OneNoteTestProperty(11, .space(own(6))), OneNoteTestProperty(12, .spaces([own(7), own(8)])), OneNoteTestProperty(13, .contexts([own(9)])),
            OneNoteTestProperty(14, .sets([inner, []])), OneNoteTestProperty(15, .sets([])), OneNoteTestProperty(16, .object(own(4))),
        ])
        let bytes = written.bytes { identifier in identifier.number }
        func resolve(_ references: [UInt32]) -> [OneNoteIdentifier] {
            references.map { number in number == 0 ? .null : own(number) }
        }
        let set = try OneNoteObjectData.properties(in: bytes, objects: resolve, spaces: resolve)
        #expect(set.values[1] == .nothing)
        #expect(set.flag(2) == true && set.flag(3) == false && set.flag(17) == nil)
        #expect(set.number(4) == 200 && set.number(5) == 60_000 && set.number(6) == 4_000_000_000 && set.number(7) == .max)
        #expect(set.data(8) == [1, 2, 3])
        #expect(set.objects(9) == [own(1)] && set.objects(10) == [own(2), own(3)] && set.objectsInPlace(10) == [own(2), .null, own(3)])
        #expect(set.spaces(11) == [own(6)] && set.spaces(12) == [own(7), own(8)])
        #expect(set.values[13] == .contexts(1))
        // The references of an inner set are taken from the same list, in their order.
        #expect(set.sets(14).count == 2 && set.sets(14)[0].objects(20) == [own(5)] && set.sets(14)[0].sets(21)[0].number(22) == 7)
        #expect(set.sets(15).isEmpty && set.objects(16) == [own(4)])
        // Each cut of it ends in an error, not in a trap.
        for count in 0..<(bytes.count - 8) { _ = try? OneNoteObjectData.properties(in: Array(bytes.prefix(count)), objects: resolve, spaces: resolve) }
    }

    @Test("The numbers of the properties are those of MS-ONE 2.1.12, with the types of their values")
    func propertyIdentifiers() {
        let object = OneNoteTestValue.object(.null), objects = OneNoteTestValue.objects([]), integer = OneNoteTestValue.integer(0)
        let data = OneNoteTestValue.data([]), flag = OneNoteTestValue.flag(false), long = OneNoteTestValue.long(0), short = OneNoteTestValue.short(0)
        let table: [(property: UInt32, value: OneNoteTestValue, documented: UInt32)] = [
            (OneNoteProperty.bold, flag, 0x0800_1C04), (OneNoteProperty.italic, flag, 0x0800_1C05), (OneNoteProperty.underline, flag, 0x0800_1C06),
            (OneNoteProperty.strikethrough, flag, 0x0800_1C07), (OneNoteProperty.superscript, flag, 0x0800_1C08), (OneNoteProperty.subscript, flag, 0x0800_1C09),
            (OneNoteProperty.fontColor, integer, 0x1400_1C0C), (OneNoteProperty.highlight, integer, 0x1400_1C0D),
            (OneNoteProperty.offsetFromParentHorizontal, integer, 0x1400_1C14), (OneNoteProperty.offsetFromParentVertical, integer, 0x1400_1C15),
            (OneNoteProperty.numberListFormat, data, 0x1C00_1C1A), (OneNoteProperty.contentChildNodes, objects, 0x2400_1C1F),
            (OneNoteProperty.elementChildNodes, objects, 0x2400_1C20), (OneNoteProperty.richEditTextUnicode, data, 0x1C00_1C22),
            (OneNoteProperty.listNodes, objects, 0x2400_1C26), (OneNoteProperty.notebookManagementEntityGuid, data, 0x1C00_1C30),
            (OneNoteProperty.pictureContainer, object, 0x2000_1C3F), (OneNoteProperty.topologyCreationTimeStamp, long, 0x1800_1C65),
            (OneNoteProperty.isTitleTime, flag, 0x0800_1C87), (OneNoteProperty.isTitleText, flag, 0x0800_1CB4), (OneNoteProperty.isTitleDate, flag, 0x0800_1CB5),
            (OneNoteProperty.listRestart, integer, 0x1400_1CB7), (OneNoteProperty.cachedTitleString, data, 0x1C00_1CF3),
            (OneNoteProperty.cachedTitleStringFromPage, data, 0x1C00_1D3C), (OneNoteProperty.structureElementChildNodes, objects, 0x2400_1D5F),
            (OneNoteProperty.childGraphSpaceElementNodes, .spaces([]), 0x2C00_1D63), (OneNoteProperty.author, data, 0x1C00_1D75),
            (OneNoteProperty.lastModifiedTime, integer, 0x1400_1D7A), (OneNoteProperty.isConflictPage, flag, 0x0800_1D7C),
            (OneNoteProperty.embeddedFileContainer, object, 0x2000_1D9B), (OneNoteProperty.embeddedFileName, data, 0x1C00_1D9C),
            (OneNoteProperty.imageFilename, data, 0x1C00_1DD7), (OneNoteProperty.isDeletedGraphSpaceContent, data, 0x1C00_1DE9),
            (OneNoteProperty.pageLevel, integer, 0x1400_1DFF), (OneNoteProperty.textRunIndex, data, 0x1C00_1E12),
            (OneNoteProperty.textRunFormatting, objects, 0x2400_1E13), (OneNoteProperty.hyperlink, flag, 0x0800_1E14), (OneNoteProperty.hidden, flag, 0x0800_1E16),
            (OneNoteProperty.hyperlinkProtected, flag, 0x0800_1E19), (OneNoteProperty.hyperlinkUrl, data, 0x1C00_1E20),
            (OneNoteProperty.textRunIsEmbeddedObject, flag, 0x0800_1E22), (OneNoteProperty.imageAltText, data, 0x1C00_1E58),
            (OneNoteProperty.mathFormatting, flag, 0x0800_3401), (OneNoteProperty.paragraphStyle, object, 0x2000_342C),
            (OneNoteProperty.metaDataObjectsAboveGraphSpace, objects, 0x2400_3442), (OneNoteProperty.paragraphStyleIdentifier, data, 0x1C00_345A),
            (OneNoteProperty.hasVersionPages, flag, 0x0800_3462), (OneNoteProperty.noteTagShape, short, 0x1000_3464), (OneNoteProperty.noteTagLabel, data, 0x1C00_3468),
            (OneNoteProperty.taskTagDueDate, integer, 0x1400_346B), (OneNoteProperty.noteTagCompleted, integer, 0x1400_346F),
            (OneNoteProperty.actionItemType, short, 0x1000_3463), (OneNoteProperty.actionItemStatus, short, 0x1000_3470),
            (OneNoteProperty.paragraphAlignment, .byte(0), 0x0C00_3477), (OneNoteProperty.noteTagDefinition, object, 0x2000_3488),
            (OneNoteProperty.textExtendedAscii, data, 0x1C00_3498), (OneNoteProperty.sectionDisplayName, data, 0x1C00_349B),
            (OneNoteProperty.webPictureContainer, object, 0x2000_34C8),
        ]
        for row in table {
            #expect(row.property == row.documented & 0x3FF_FFFF, "\(OneNoteNumber.hexadecimal(row.documented))")
            #expect(row.value.type == row.documented >> 26 & 0x1F, "\(OneNoteNumber.hexadecimal(row.documented))")
        }
    }

    @Test("The later of two revisions has the word, and what the earlier one has besides stays (2.1.9)")
    func revisions() async throws {
        for form in OneNoteTestForm.allCases {
            var page = OneNotePageBuilder(number: 1, title: "Page")
            let first = page.paragraph([OneNoteTestRun("as it was")]), second = page.paragraph([OneNoteTestRun("unchanged")])
            page.outline([page.line(first), page.line(second)])
            page.laterRevisions = [
                [OneNoteTestObject(first, OneNoteKind.richText, [OneNoteTestProperty(OneNoteProperty.richEditTextUnicode, .text("once changed"))])],
                [OneNoteTestObject(first, OneNoteKind.richText, [OneNoteTestProperty(OneNoteProperty.richEditTextUnicode, .text("as it is"))])],
            ]
            let bytes = OneNoteSectionBuilder([page]).bytes(form)
            try await importing(tree([(path: "S.one", bytes: bytes)])) { vault, _ throws in
                let text = try vault.text("Import/S/Page.md")
                #expect(text.contains("as it is") && text.contains("unchanged") && !text.contains("once") && !text.contains("as it was"))
            }
        }
    }

    @Test("The moments of the two clocks (MS-ONE 2.3.1), and the ones that are none")
    func clocks() {
        #expect(OneNotePageReader.seconds(fileTime: OneNoteTestTime.noon) == 1_262_347_200)
        #expect(OneNotePageReader.seconds(time32: UInt64(OneNoteTestTime.oneOClock)) == 1_262_350_800)
        #expect(OneNotePageReader.seconds(fileTime: 0) == nil && OneNotePageReader.seconds(time32: 0) == nil && OneNotePageReader.seconds(time32: .max) == nil)
        #expect(OneNotePageReader.seconds(fileTime: .max) != nil)
    }
}

@Suite("OneNote sections as they are downloaded (MS-ONESTORE 2.8, MS-FSSHTTPB)")
struct OneNotePackageTests {
    private typealias Writer = OneNotePackageWriter

    @Test("Compact integers: those of the examples in 4.2 and 4.3, and the edges of each size of 2.2.1.1")
    func compactIntegers() throws {
        let documented: [(bytes: String, number: UInt64)] = [
            ("1C F9 08", 73_507), ("FC F8 08", 73_503), ("03", 1), ("05", 2), ("07", 3), ("09", 4), ("0B", 5), ("2F", 0x17), ("E9", 116), ("DF", 111), ("00", 0),
        ]
        for test in documented {
            let bytes = hexadecimalBytes(test.bytes)
            var reader = OneNoteByteReader(bytes)
            #expect(try reader.compactInteger() == test.number)
            #expect(reader.left == 0)
            #expect(Writer.compact(test.number) == bytes)
        }
        for bits in 1...64 {
            let power = bits == 64 ? UInt64.max : UInt64(1) << UInt64(bits) - 1
            for number in [power, power / 2 + 1] {
                let bytes = Writer.compact(number)
                var reader = OneNoteByteReader(bytes)
                #expect(try reader.compactInteger() == number)
                #expect(bytes.count == (bits > 49 ? 9 : (bits + 6) / 7))
            }
        }
    }

    @Test("Extended GUIDs: those of the examples, and the five sizes of 2.2.1.7")
    func identifiers() throws {
        let documented: [(bytes: String, guid: String, number: UInt32)] = [
            ("0C 8E FC 0B 2C 04 9B 61 4C AB 49 48 45 E6 03 EC A0", "{2C0BFC8E-9B04-4C61-AB49-4845E603ECA0}", 1),
            ("60 0C 8E FC 0B 2C 04 9B 61 4C AB 49 48 45 E6 03 EC A0", "{2C0BFC8E-9B04-4C61-AB49-4845E603ECA0}", 0x31),
            ("14 B9 FA DE 84 A3 AA 0D 4A A3 A8 52 0C 77 AC 70 73", "{84DEFAB9-AAA3-4A0D-A3A8-520C77AC7073}", 2),
            ("80 13 38 0C DE AF 7C 55 4E 95 0E 65 7A D3 A3 FA 63 01 00 00 11", "{4E557CAF-0E95-7A65-D3A3-FA6301000011}", 0xDE0C_3813),
        ]
        for test in documented {
            let bytes = hexadecimalBytes(test.bytes), identifier = OneNoteIdentifier(guid: guid(test.guid), number: test.number)
            var reader = OneNoteByteReader(bytes)
            #expect(try reader.packedIdentifier() == identifier)
            #expect(Writer.packed(identifier) == bytes)
        }
        for number: UInt32 in [0, 31, 32, 1_023, 1_024, 131_071, 131_072, .max] {
            let identifier = OneNoteIdentifier(guid: guid("{2C0BFC8E-9B04-4C61-AB49-4845E603ECA0}"), number: number)
            var reader = OneNoteByteReader(Writer.packed(identifier))
            #expect(try reader.packedIdentifier() == identifier)
        }
        var damaged = OneNoteByteReader([UInt8](repeating: 1, count: 30))
        #expect(throws: ReportedError.self) { try damaged.packedIdentifier() }
    }

    @Test("Headers of stream objects: those of the examples in 4.1 to 4.3 (2.2.1.5)")
    func streamHeaders() throws {
        let documented: [(number: UInt32, kind: UInt32, count: Int, isCompound: Bool)] = [
            (0x560C, 0x01, 43, true), (0x580C, 0x01, 44, true), (0x00EC, 0x1D, 0, true), (0x32C0, 0x18, 25, false), (0x00F4, 0x1E, 0, true),
            (0x2060, 0x0C, 16, false), (0x6638, 0x07, 51, false), (0x2258, 0x0B, 17, false), (0x24D0, 0x1A, 18, false), (0x22C8, 0x19, 17, false),
            (0x5488, 0x11, 42, false), (0x9A70, 0x0E, 77, false), (0x7668, 0x0D, 59, false), (0x02AC, 0x15, 1, true), (0x0084, 0x10, 0, true),
        ]
        for test in documented {
            let bytes = Writer.start(test.kind, count: test.count, isCompound: test.isCompound)
            #expect(bytes == [UInt8(test.number & 0xFF), UInt8(test.number >> 8)])
            var reader = OneNoteByteReader(bytes)
            #expect(try OneNoteStreamHeader.read(from: &reader) == OneNoteStreamHeader(kind: test.kind, count: UInt64(test.count), isCompound: test.isCompound))
        }
        // In 32 bits.
        let long: [(number: UInt32, kind: UInt32, count: Int, isCompound: Bool)] = [
            (0x03EC_00B2, 0x16, 502, false), (0x0006_02DA, 0x5B, 3, false), (0x0008_02CA, 0x59, 4, false),
        ]
        for test in long {
            var data = LittleEndianBytes()
            data.add32(test.number)
            #expect(Writer.start(test.kind, count: test.count, isCompound: test.isCompound) == data.bytes)
            var reader = OneNoteByteReader(data.bytes)
            #expect(try OneNoteStreamHeader.read(from: &reader) == OneNoteStreamHeader(kind: test.kind, count: UInt64(test.count), isCompound: test.isCompound))
        }
        // The ends of objects, in one byte and in two.
        let ends: [(bytes: String, kind: UInt32)] = [("05", 0x01), ("55", 0x15), ("75", 0x1D), ("79", 0x1E), ("41", 0x10), ("0B 01", 0x42), ("03 01", 0x40)]
        for test in ends {
            let bytes = hexadecimalBytes(test.bytes)
            var reader = OneNoteByteReader(bytes)
            #expect(try OneNoteStreamHeader.read(from: &reader) == OneNoteStreamHeader(kind: test.kind, isEnd: true))
            #expect(Writer.end(Int(test.kind)) == bytes)
        }
        // A length that does not fit in 15 bits follows in a number of its own.
        var reader = OneNoteByteReader(Writer.start(0x16, count: 100_000))
        #expect(try OneNoteStreamHeader.read(from: &reader).count == 100_000)
    }

    /// The elements of the request in MS-FSSHTTPB 4.3.2 to 4.3.6, the 502 bytes of an object it leaves out as zeros.
    static var documentedElements: [UInt8] {
        var bytes = hexadecimalBytes("""
        0C 56 0C 8E FC 0B 2C 04 9B 61 4C AB 49 48 45 E6 03 EC A0 80 47 AF 30 54 71 6E 9B 40 98 06 70 7E 81 8D C1 02 01 00 00 00 00 00 00 00
        0B EC 00 C0 32 80 13 38 0C DE AF 7C 55 4E 95 0E 65 7A D3 A3 FA 63 01 00 00 11 03 21 2F 00 75 F4 00 B2 00 EC 03
        """)
        bytes.append(contentsOf: [UInt8](repeating: 0, count: 502))
        bytes.append(contentsOf: hexadecimalBytes("""
        79 05
        0C 56 0C 99 FA 30 D7 2C 12 88 42 B7 22 0A 12 5C FD A7 E5 80 47 AF 30 54 71 6E 9B 40 98 06 70 7E 81 8D C1 02 32 00 00 00 00 00 00 00
        05 60 20 94 33 B9 0E 1D 57 E9 41 AA D3 88 0D 92 D3 19 55 38 66 14 B9 FA DE 84 A3 AA 0D 4A A3 A8 52 0C 77 AC 70 73
        0C B9 FA DE 84 A3 AA 0D 4A A3 A8 52 0C 77 AC 70 73 0C 65 46 2A 6F C8 42 C7 46 BA B4 E2 8F DC E1 E3 2B 05
        0C 58 60 0C 8E FC 0B 2C 04 9B 61 4C AB 49 48 45 E6 03 EC A0 80 47 AF 30 54 71 6E 9B 40 98 06 70 7E 81 8D C1 02 33 00 00 00 00 00 00 00
        07 58 22 0C 3A FE 28 71 BE DC 01 43 BD 84 71 6C 45 6C 80 8A 05
        0C 56 0C 05 A9 D1 DF 9C 9B 2E 42 B2 59 81 7A F3 51 14 54 80 47 AF 30 54 71 6E 9B 40 98 06 70 7E 81 8D C1 02 34 00 00 00 00 00 00 00
        09 D0 24 0C 3A FE 28 71 BE DC 01 43 BD 84 71 6C 45 6C 80 8A 00 50 4C 14 B9 FA DE 84 A3 AA 0D 4A A3 A8 52 0C 77 AC 70 73
        80 13 38 0C DE AF 7C 55 4E 95 0E 65 7A D3 A3 FA 63 01 00 00 11 C8 22 0C 8E FC 0B 2C 04 9B 61 4C AB 49 48 45 E6 03 EC A0 05
        0C 56 0C 8E 2E 2E 05 D1 C0 86 48 9C 51 29 D6 61 71 4F 67 80 0A 4E D0 67 25 4F E5 43 91 48 B7 28 D3 AB 89 77 01 00 00 00 00 00 00 00
        03 88 54 0C 99 FA 30 D7 2C 12 88 42 B7 22 0A 12 5C FD A7 E5 80 B8 50 CF AB 8E 91 64 BF 98 06 70 7E 81 8D C1 02 3E 00 00 00 00 00 00 00
        70 9A 0C B9 FA DE 84 A3 AA 0D 4A A3 A8 52 0C 77 AC 70 73 0C 65 46 2A 6F C8 42 C7 46 BA B4 E2 8F DC E1 E3 2B
        60 0C 8E FC 0B 2C 04 9B 61 4C AB 49 48 45 E6 03 EC A0 80 B8 50 CF AB 8E 91 64 BF 98 06 70 7E 81 8D C1 02 40 00 00 00 00 00 00 00
        68 76 0C 3A FE 28 71 BE DC 01 43 BD 84 71 6C 45 6C 80 8A 0C 05 A9 D1 DF 9C 9B 2E 42 B2 59 81 7A F3 51 14 54
        80 B8 50 CF AB 8E 91 64 BF 98 06 70 7E 81 8D C1 02 3F 00 00 00 00 00 00 00 05
        """))
        return bytes
    }

    @Test("The elements of 4.3.2 to 4.3.6 in the packaging of MS-ONESTORE 2.8.1 lead from the index to the objects of the cell")
    func documentedPackage() async throws {
        let index = OneNoteIdentifier(guid: guid("{052E2E8E-C0D1-4886-9C51-29D661714F67}"), number: 1)
        let bytes = Writer.package(index: index, elements: OneNotePackageTests.documentedElements)
        var file = try await OneNoteSectionFile.open(MemoryRandomAccessSource(bytes))
        #expect(file.rootSpace == OneNoteIdentifier(guid: guid("{6F2A4665-42C8-46C7-BAB4-E28FDCE1E32B}"), number: 1))
        let space = try #require(try await file.objectSpace(file.rootSpace))
        // The example lists one object, without what it is, and names no root of a section.
        #expect(space.objects.isEmpty && space.roots.isEmpty && !space.isEncrypted)
        #expect(file.problems == [])
        #expect(try await file.objectSpace(index) == nil)
        // Without the group, that is said.
        var elements = OneNotePackageTests.documentedElements
        elements[3] ^= 0xFF
        var without = try await OneNoteSectionFile.open(MemoryRandomAccessSource(Writer.package(index: index, elements: elements)))
        _ = try await without.objectSpace(without.rootSpace)
        #expect(without.problems == ["a group of objects is not in the file, so something may be missing"])
    }

    @Test("References stand for the identifiers beside them in their order, nulls and repeated ones among them (MS-ONESTORE 2.7.8)")
    func references() throws {
        func own(_ number: UInt32) -> OneNoteIdentifier { OneNoteIdentifier(guid: guid("{2C0BFC8E-9B04-4C61-AB49-4845E603ECA0}"), number: number) }
        let first = own(1), second = own(2)
        func object(_ list: [OneNoteIdentifier], beside: [OneNoteIdentifier]) -> [UInt8] {
            let set = OneNoteTestPropertySet([OneNoteTestProperty(5, .objects(list))]).bytes { identifier in identifier.number }
            var bytes = Writer.packed(beside)
            bytes.append(0)
            bytes.append(contentsOf: Writer.compact(UInt64(set.count)))
            bytes.append(contentsOf: set)
            return bytes
        }
        let nullBetween = try OneNotePackage.properties(in: object([first, .null, second], beside: [first, second]))
        #expect(nullBetween.objectsInPlace(5) == [first, .null, second])
        let each = try OneNotePackage.properties(in: object([first, second, first], beside: [first, second, first]))
        #expect(each.objects(5) == [first, second, first])
        let once = try OneNotePackage.properties(in: object([first, second, first], beside: [first, second]))
        #expect(once.objects(5) == [first, second, first])
        #expect(throws: ReportedError.self) { try OneNotePackage.properties(in: object([first, second], beside: [first])) }
        #expect(throws: ReportedError.self) { try OneNotePackage.properties(in: object([first], beside: [first, second])) }
    }

    @Test("A page with earlier versions: the cells in other contexts are not mistaken for pages (MS-ONESTORE 2.7.3)")
    func contexts() throws {
        let page = OneNoteExampleSection.pageSpace, version = OneNoteExampleSection.sectionSpace
        let set = OneNoteTestPropertySet([OneNoteTestProperty(5, .spaces([page])), OneNoteTestProperty(6, .contexts([version]))]).bytes { identifier in identifier.number }
        var bytes: [UInt8] = [0]
        bytes.append(contentsOf: Writer.packedCells([page], contexts: [version], of: page))
        bytes.append(contentsOf: Writer.compact(UInt64(set.count)))
        bytes.append(contentsOf: set)
        #expect(try OneNotePackage.properties(in: bytes).spaces(5) == [page])
    }

    @Test("What a file is, by the GUIDs at its start (MS-ONESTORE 2.3.1 and 2.8.1)")
    func kinds() {
        let section = [OneNoteExampleSection.section, OneNoteExampleSection.page]
        #expect(OneNoteSectionFile.kind(ofFileStartingWith: Array(OneNoteExampleStore.file.prefix(128))) == .section)
        #expect(OneNoteSectionFile.kind(ofFileStartingWith: Writer.bytes(section)) == .section)
        #expect(OneNoteSectionFile.kind(ofFileStartingWith: Writer.bytes(section, schema: Writer.tableOfContentsSchema)) == .tableOfContents)
        var table = OneNoteExampleStore.file
        var type = LittleEndianBytes()
        type.add(guid("{43FF2FA1-EFD9-4C76-9EE2-10EA5722765F}"))
        table.replaceSubrange(0..<16, with: type.bytes)
        #expect(OneNoteSectionFile.kind(ofFileStartingWith: table) == .tableOfContents)
        #expect(OneNoteSectionFile.kind(ofFileStartingWith: Array(table.prefix(63))) == nil)
        #expect(OneNoteSectionFile.kind(ofFileStartingWith: [UInt8](repeating: 0, count: 200)) == nil)
    }
}
