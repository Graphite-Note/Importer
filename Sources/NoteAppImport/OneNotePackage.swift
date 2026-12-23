/**
 * File: OneNotePackage.swift
 * --------------------------
 * Layer: Note apps
 * Description: The form a section has when it is downloaded: a package of data elements, which hold the revisions of every
 *              page and the objects of each as the synchronization of OneNote sends them.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore

/// The header of a stream object, or its end (MS-FSSHTTPB 2.2.1.5).
struct OneNoteStreamHeader: Equatable {
    var kind: UInt32
    var count: UInt64 = 0
    /// Whether other stream objects follow its content, up to its end.
    var isCompound = false
    var isEnd = false

    /// The longest header: four bytes and a length of nine.
    static let maximumSize = 13

    static func read(from reader: inout OneNoteByteReader) throws -> OneNoteStreamHeader {
        let start = UInt32(try reader.uint8())
        switch start & 0b11 {
        case 0b01: return OneNoteStreamHeader(kind: start >> 2, isEnd: true)
        case 0b11:
            let rest = UInt32(try reader.uint8())
            return OneNoteStreamHeader(kind: (start | rest << 8) >> 2, isEnd: true)
        case 0b00:
            let rest = UInt32(try reader.uint8())
            let header = start | rest << 8
            return OneNoteStreamHeader(kind: header >> 3 & 0x3F, count: UInt64(header >> 9), isCompound: header & 0b100 != 0)
        default:
            let rest = UInt32(try reader.number(ofByteCount: 3))
            let header = start | rest << 8
            let count = header >> 17
            return OneNoteStreamHeader(kind: header >> 3 & 0x3FFF, count: count == 0x7FFF ? try reader.compactInteger() : UInt64(count), isCompound: header & 0b100 != 0)
        }
    }
}

/// The numbers of the stream objects that are read (MS-FSSHTTPB 2.2.1.5.1 and 2.2.1.5.2).
enum OneNoteStreamKind {
    static let dataElement: UInt32 = 0x01
    static let blob: UInt32 = 0x02
    static let excludedObjectData: UInt32 = 0x03
    static let blobDeclaration: UInt32 = 0x05
    static let storageManifestRoot: UInt32 = 0x07
    static let revisionRoot: UInt32 = 0x0A
    static let currentRevision: UInt32 = 0x0B
    static let revisionMapping: UInt32 = 0x0D
    static let cellMapping: UInt32 = 0x0E
    static let manifestMapping: UInt32 = 0x11
    static let dataElementPackage: UInt32 = 0x15
    static let objectData: UInt32 = 0x16
    static let objectDeclaration: UInt32 = 0x18
    static let revisionGroup: UInt32 = 0x19
    static let revisionManifest: UInt32 = 0x1A
    static let blobReference: UInt32 = 0x1C
    static let packaging: UInt32 = 0x7A
}

/// Goes through the stream objects of a part of a file, whose content is read only where it is asked for.
private struct StreamObjects {
    var position: UInt64
    /// The compound objects the position is in.
    private var open: [UInt32] = []
    private static let maximumDepth = 16

    init(at position: UInt64) {
        self.position = position
    }

    struct Item {
        var header: OneNoteStreamHeader
        /// Where the object's own content is.
        var content: OneNoteRange
        /// How many objects it is in.
        var depth: Int
    }

    /// The next stream object or the end of one.
    mutating func next(in source: inout OneNoteSource) async throws -> Item {
        var reader = try await source.reader(at: position, upTo: OneNoteStreamHeader.maximumSize)
        let before = reader.left
        let header = try OneNoteStreamHeader.read(from: &reader)
        let start = position + UInt64(before - reader.left)
        let content = OneNoteRange(offset: start, count: header.count)
        guard source.holds(content), let end = content.end else { throw ReportedError("a part of it lies past its end") }
        position = end
        if header.isEnd {
            guard open.popLast() == header.kind else { throw ReportedError("its parts do not end where they should") }
        } else if header.isCompound {
            guard open.count < StreamObjects.maximumDepth else { throw ReportedError("its parts lie too deep inside each other") }
            open.append(header.kind)
            return Item(header: header, content: content, depth: open.count - 1)
        }
        return Item(header: header, content: content, depth: open.count)
    }
}

/// A downloaded section.
struct OneNotePackage: Sendable {
    /// One revision of a cell: the state of an object space (MS-FSSHTTPB 2.2.1.12.5).
    private struct Revision {
        var base: OneNoteIdentifier
        var roots: [UInt32: OneNoteIdentifier] = [:]
        var groups: [OneNoteIdentifier] = []
    }

    private(set) var rootSpace = OneNoteIdentifier.null
    private(set) var problems: [String] = []
    /// The current revision of each cell.
    private var currentRevisions: [OneNoteCell: OneNoteIdentifier] = [:]
    private var revisions: [OneNoteIdentifier: Revision] = [:]
    /// Where the stream objects of each object group start.
    private var groups: [OneNoteIdentifier: UInt64] = [:]
    private var blobs: [OneNoteIdentifier: OneNoteRange] = [:]

    static let sectionSchema = OneNoteGUID(0x1F93_7CB4, 0xB26F, 0x445F, 0xB9F8_17E2_0160_E461)
    static let tableOfContentsSchema = OneNoteGUID(0xE4DB_FD38, 0xE5C7, 0x408B, 0xA8A1_0E7B_421E_1F5F)
    /// The context every current state is in (MS-ONESTORE 2.7.3), and the root that names the section's own cell (2.7.1).
    static let defaultContext = OneNoteIdentifier(guid: OneNoteGUID(0x84DE_FAB9, 0xAAA3, 0x4A0D, 0xA3A8_520C_77AC_7073), number: 1)
    static let dataRoot = OneNoteIdentifier(guid: defaultContext.guid, number: 2)
    /// The GUID of the roots of a revision, whose numbers are their roles (2.7.4).
    static let revisionRoots = OneNoteGUID(0x4A37_17F8, 0x1C14, 0x49E7, 0x9526_81D9_42DE_1741)
    private static let encryptionRole: UInt32 = 3
    /// The group of a revision with this difference to it holds the data of its encryption (2.7.7).
    static let encryptionGroupMask = OneNoteGUID(0x0FE4_F06F, 0xBB18, 0x4F79, 0xB3D6_BC15_7D53_3D23)

    /// What the start of the package tells: the element that is its index, what it holds, and where its elements begin.
    static func start(of bytes: [UInt8]) throws -> (index: OneNoteIdentifier, schema: OneNoteGUID, elements: Int) {
        var reader = OneNoteByteReader(bytes)
        try reader.skip(68)
        let header = try OneNoteStreamHeader.read(from: &reader)
        guard header.kind == OneNoteStreamKind.packaging, header.isCompound, let count = Int(exactly: header.count) else { throw ReportedError("its start is damaged") }
        var content = try reader.part(count)
        return (try content.packedIdentifier(), try content.guid(), reader.position)
    }

    // MARK: Opening

    static func open(_ source: inout OneNoteSource) async throws -> OneNotePackage {
        let start = try start(of: try await source.bytes(OneNoteRange(offset: 0, count: min(source.size, 160))))
        var objects = StreamObjects(at: UInt64(start.elements))
        guard try await objects.next(in: &source).header.kind == OneNoteStreamKind.dataElementPackage else { throw ReportedError("its start is damaged") }

        var package = OneNotePackage()
        var index = Index()
        while true {
            let item = try await objects.next(in: &source)
            if item.header.isEnd, item.depth == 0 { break }
            // Only the elements themselves are at this depth.
            guard item.depth == 1, !item.header.isEnd else { continue }
            guard item.header.kind == OneNoteStreamKind.dataElement else { continue }
            var content = try await reader(of: item.content, in: &source)
            let identifier = try content.packedIdentifier()
            try content.skipSerialNumber()
            let kind = try content.compactInteger()
            try await package.readElement(identifier, kind: kind, isIndex: identifier == start.index, objects: &objects, index: &index, source: &source)
        }
        try package.resolve(index)
        return package
    }

    /// What the elements say of each other, until all are read.
    private struct Index {
        /// The element of each cell's manifest and of each revision, by the storage index.
        var cellManifests: [OneNoteCell: OneNoteIdentifier] = [:]
        var revisionElements: [OneNoteIdentifier: OneNoteIdentifier] = [:]
        /// The current revision each cell manifest names.
        var current: [OneNoteIdentifier: OneNoteIdentifier] = [:]
        /// The revision each revision manifest is of.
        var revisionOfElement: [OneNoteIdentifier: OneNoteIdentifier] = [:]
        var dataCell: OneNoteCell?
    }

    /// The most bytes of a stream object that hold identifiers and counts alone.
    private static let maximumContentSize: UInt64 = 1 << 16

    private static func reader(of content: OneNoteRange, in source: inout OneNoteSource) async throws -> OneNoteByteReader {
        try await source.reader(at: content.offset, upTo: Int(min(content.count, maximumContentSize)))
    }

    /// Reads the objects of one element up to its end.
    private mutating func readElement(_ identifier: OneNoteIdentifier, kind: UInt64, isIndex: Bool, objects: inout StreamObjects, index: inout Index,
                                      source: inout OneNoteSource) async throws {
        if kind == 5 { groups[identifier] = objects.position }
        if kind == 6 { note("a part of it was sent in pieces, which are not read") }
        var revision: OneNoteIdentifier?
        while true {
            let item = try await objects.next(in: &source)
            if item.header.isEnd, item.depth == 1 { return }
            guard item.depth == 2, !item.header.isEnd else { continue }
            // Groups are read when a page needs them, and blobs only copied.
            if kind == 5 { continue }
            if kind == 0x0A {
                if item.header.kind == OneNoteStreamKind.blob { blobs[identifier] = item.content }
                continue
            }
            var content = try await OneNotePackage.reader(of: item.content, in: &source)
            switch (kind, item.header.kind) {
            case (1, OneNoteStreamKind.cellMapping) where isIndex: index.cellManifests[try content.cell()] = try content.packedIdentifier()
            case (1, OneNoteStreamKind.revisionMapping) where isIndex: index.revisionElements[try content.packedIdentifier()] = try content.packedIdentifier()
            case (2, OneNoteStreamKind.storageManifestRoot):
                let root = try content.packedIdentifier()
                let cell = try content.cell()
                if root == OneNotePackage.dataRoot { index.dataCell = cell }
            case (3, OneNoteStreamKind.currentRevision): index.current[identifier] = try content.packedIdentifier()
            case (4, OneNoteStreamKind.revisionManifest):
                let own = try content.packedIdentifier()
                revision = own
                index.revisionOfElement[identifier] = own
                revisions[own] = Revision(base: try content.packedIdentifier())
            case (4, OneNoteStreamKind.revisionRoot):
                let root = try content.packedIdentifier()
                let object = try content.packedIdentifier()
                if let revision, root.guid == OneNotePackage.revisionRoots { revisions[revision]?.roots[root.number] = object }
            case (4, OneNoteStreamKind.revisionGroup): if let revision { revisions[revision]?.groups.append(try content.packedIdentifier()) }
            default: break
            }
        }
    }

    private mutating func note(_ problem: String) {
        if problems.count < 20, !problems.contains(problem) { problems.append(problem) }
    }

    /// Finds the current revision of each cell from what the elements say.
    private mutating func resolve(_ index: Index) throws {
        guard let dataCell = index.dataCell else { throw ReportedError("it does not say where its pages are") }
        rootSpace = dataCell.space
        for (cell, manifest) in index.cellManifests {
            guard let current = index.current[manifest] else {
                note("a page's state is not in the file")
                continue
            }
            // The index gives the element of a revision, and the element says whose it is.
            currentRevisions[cell] = index.revisionElements[current].flatMap { index.revisionOfElement[$0] } ?? current
        }
    }

    // MARK: Object spaces

    /// The current state of the object space `identifier`: the objects of its revision over those of the revisions below it.
    mutating func objectSpace(_ identifier: OneNoteIdentifier, in source: inout OneNoteSource) async throws -> OneNoteObjectSpace? {
        guard var next = currentRevisions[OneNoteCell(context: OneNotePackage.defaultContext, space: identifier)] else { return nil }
        var chain: [(identifier: OneNoteIdentifier, revision: Revision)] = []
        var seen: Set<OneNoteIdentifier> = []
        while !next.isNull {
            guard seen.insert(next).inserted, let revision = revisions[next] else {
                note(OneNoteRevisionStore.missingRevision)
                break
            }
            chain.append((next, revision))
            next = revision.base
        }
        guard !chain.isEmpty else { throw ReportedError("its current state is not in the file") }

        var space = OneNoteObjectSpace()
        for (identifier, revision) in chain {
            let encryption = OneNoteIdentifier(guid: identifier.guid ^ OneNotePackage.encryptionGroupMask, number: identifier.number)
            if revision.roots[OneNotePackage.encryptionRole] != nil || revision.groups.contains(encryption) { space.isEncrypted = true }
        }
        if space.isEncrypted { return space }
        for (_, revision) in chain.reversed() {
            for (role, object) in revision.roots { space.roots[role] = object }
            for group in revision.groups {
                guard let start = groups[group] else {
                    note("a group of objects is not in the file, so something may be missing")
                    continue
                }
                try await readGroup(at: start, into: &space, in: &source)
            }
        }
        return space
    }

    /// The parts an object is sent in (MS-ONESTORE 2.7.6).
    private enum Partition {
        static let properties: UInt64 = 1
        static let file: UInt64 = 2
        static let kind: UInt64 = 4
    }

    /// Adds the objects of a group to `space`. Each object is declared first, then the data of all follow in the same order.
    private mutating func readGroup(at start: UInt64, into space: inout OneNoteObjectSpace, in source: inout OneNoteSource) async throws {
        var declared: [(object: OneNoteIdentifier, partition: UInt64)] = []
        var kinds: [OneNoteIdentifier: UInt32] = [:]
        var properties: [OneNoteIdentifier: OneNoteRange] = [:]
        var files: [OneNoteIdentifier: OneNoteStoredFile] = [:]
        var place = 0
        // The walk starts inside the element, so its end is the end of nothing opened here.
        var objects = StreamObjects(at: start)
        while true {
            var reader = try await source.reader(at: objects.position, upTo: OneNoteStreamHeader.maximumSize)
            let header = try OneNoteStreamHeader.read(from: &reader)
            if header.isEnd, header.kind == OneNoteStreamKind.dataElement { break }
            let item = try await objects.next(in: &source)
            guard !item.header.isEnd else { continue }
            switch item.header.kind {
            case OneNoteStreamKind.objectDeclaration:
                var content = try await OneNotePackage.reader(of: item.content, in: &source)
                declared.append((try content.packedIdentifier(), try content.compactInteger()))
            case OneNoteStreamKind.blobDeclaration:
                var content = try await OneNotePackage.reader(of: item.content, in: &source)
                let object = try content.packedIdentifier()
                _ = try content.packedIdentifier()
                declared.append((object, try content.compactInteger()))
            case OneNoteStreamKind.objectData, OneNoteStreamKind.blobReference, OneNoteStreamKind.excludedObjectData:
                guard place < declared.count else { throw ReportedError("a group of its objects is damaged") }
                let (object, partition) = declared[place]
                place += 1
                if item.header.kind == OneNoteStreamKind.excludedObjectData {
                    if partition == Partition.file { files[object] = .missing("it was not downloaded with the section") }
                    continue
                }
                if partition == Partition.properties {
                    properties[object] = item.content
                    continue
                }
                guard partition == Partition.kind || partition == Partition.file else { continue }
                var content = try await OneNotePackage.reader(of: item.content, in: &source)
                let before = content.left
                _ = try content.packedIdentifiers()
                _ = try content.cells()
                if item.header.kind == OneNoteStreamKind.blobReference {
                    let blob = try content.packedIdentifier()
                    files[object] = blobs[blob].map { .inside($0) } ?? .missing("its data is not in the file")
                } else {
                    let count = try content.compactInteger()
                    if partition == Partition.kind {
                        guard count == 4 else { throw ReportedError("a group of its objects is damaged") }
                        kinds[object] = try content.uint32()
                    } else {
                        let data = OneNoteRange(offset: item.content.offset + UInt64(before - content.left), count: count)
                        files[object] = source.holds(data) ? .inside(data) : .missing("its data is damaged")
                    }
                }
            default: break
            }
        }
        if place < declared.count { note("a group of objects holds less than it lists, so something may be missing") }
        for (object, kind) in kinds {
            let content: OneNoteObject.Content
            if OneNoteKind.isFileData(kind) {
                content = .file(files[object] ?? .missing("its data is not in the file"))
            } else {
                content = properties[object].map { .packaged($0) } ?? .none
            }
            space.objects[object] = OneNoteObject(kind: kind, content: content)
        }
    }

    /// The properties in the content of an Object Data (2.7.6): the identifiers its references stand for, in their order,
    /// then the properties.
    static func properties(in bytes: [UInt8]) throws -> OneNotePropertySet {
        var reader = OneNoteByteReader(bytes)
        let objects = try reader.packedIdentifiers()
        let cells = try reader.cells()
        guard let count = Int(exactly: try reader.compactInteger()) else { throw OneNoteByteReader.endsEarly }
        return try OneNoteObjectData.properties(in: try reader.bytes(count)) { references in
            guard let mapped = mapped(references, to: objects) else { throw ReportedError("the objects it refers to are not those it lists") }
            return mapped
        } spaces: { references in
            // The cells of earlier versions of a page are listed too, in contexts of their own.
            let current = cells.filter { $0.context == defaultContext }.map { $0.space }
            return mapped(references, to: current) ?? mapped(references, to: cells.map { $0.space })
                ?? references.map { OneNoteIdentifier(guid: .zero, number: $0) }
        }
    }

    /// The identifiers `references` stand for: the first that is not null for the first, and so on (2.7.8). `nil` when there
    /// are not as many, whether each place or each different reference has one.
    private static func mapped(_ references: [UInt32], to identifiers: [OneNoteIdentifier]) -> [OneNoteIdentifier]? {
        let present = references.filter { $0 != 0 }
        if present.count == identifiers.count {
            var next = identifiers.makeIterator()
            return references.map { $0 == 0 ? .null : next.next() ?? .null }
        }
        var table: [UInt32: OneNoteIdentifier] = [:]
        for reference in present where table[reference] == nil {
            guard table.count < identifiers.count else { return nil }
            table[reference] = identifiers[table.count]
        }
        guard table.count == identifiers.count else { return nil }
        return references.map { table[$0] ?? .null }
    }
}
