/**
 * File: OneNoteRevisionStore.swift
 * --------------------------------
 * Layer: Note apps
 * Description: The form a section has on a disk, a revision store: a header, a log of transactions, and lists of nodes in
 *              fragments, which lead to the revisions of every page and to the objects of each.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore

/// One node of a list (FileNode, MS-ONESTORE 2.4.3).
struct OneNoteFileNode {
    var kind: UInt32
    /// The part of the file it refers to, `nil` for null and for a node that refers to none.
    var reference: OneNoteRange?
    var body: OneNoteByteReader
}

/// The numbers of the nodes that are read (2.4.3).
enum OneNoteFileNodeKind {
    static let objectSpaceManifestRoot: UInt32 = 0x004
    static let objectSpaceManifestList: UInt32 = 0x008
    static let objectSpaceManifestStart: UInt32 = 0x00C
    static let revisionManifestList: UInt32 = 0x010
    static let revisionManifestListStart: UInt32 = 0x014
    static let revisionManifestEnd: UInt32 = 0x01C
    static let revisionManifestStart: UInt32 = 0x01E
    static let revisionManifestStartInContext: UInt32 = 0x01F
    static let globalIdentifierTableStart: UInt32 = 0x022
    static let globalIdentifierTableEntry: UInt32 = 0x024
    static let globalIdentifierTableEnd: UInt32 = 0x028
    static let rootObjectReference: UInt32 = 0x05A
    static let revisionRole: UInt32 = 0x05C
    static let revisionRoleInContext: UInt32 = 0x05D
    static let fileDataDeclaration: UInt32 = 0x072
    static let fileDataDeclarationLargeCount: UInt32 = 0x073
    static let encryptionData: UInt32 = 0x07C
    static let dependencyOverrides: UInt32 = 0x084
    static let dataSignature: UInt32 = 0x08C
    static let fileDataStoreList: UInt32 = 0x090
    static let fileDataStoreObject: UInt32 = 0x094
    static let objectDeclaration: UInt32 = 0x0A4
    static let objectDeclarationLargeCount: UInt32 = 0x0A5
    static let objectGroupList: UInt32 = 0x0B0
    static let objectGroupStart: UInt32 = 0x0B4
    static let objectGroupEnd: UInt32 = 0x0B8
    static let hashedChunk: UInt32 = 0x0C2
    static let readOnlyObjectDeclaration: UInt32 = 0x0C4
    static let readOnlyObjectDeclarationLargeCount: UInt32 = 0x0C5
    static let chunkTerminator: UInt32 = 0x0FF

    /// Whether `kind` is one of those above.
    static func isKnown(_ kind: UInt32) -> Bool {
        if hasReference(kind) { return true }
        switch kind {
        case objectSpaceManifestRoot, objectSpaceManifestStart, revisionManifestListStart, revisionManifestEnd, revisionManifestStart,
            revisionManifestStartInContext, globalIdentifierTableStart, globalIdentifierTableEntry, globalIdentifierTableEnd, rootObjectReference,
            revisionRole, revisionRoleInContext, fileDataDeclaration, fileDataDeclarationLargeCount, dataSignature, objectGroupStart, objectGroupEnd:
            return true
        default: return false
        }
    }

    /// Whether a node of `kind` starts with a reference. The node's own bits say so too (BaseType), but the published
    /// example has a node without a reference whose bits claim one (3.3), so the number decides.
    static func hasReference(_ kind: UInt32) -> Bool {
        switch kind {
        case objectSpaceManifestList, revisionManifestList, encryptionData, dependencyOverrides, fileDataStoreList, fileDataStoreObject,
            objectDeclaration, objectDeclarationLargeCount, objectGroupList, hashedChunk, readOnlyObjectDeclaration, readOnlyObjectDeclarationLargeCount:
            return true
        default: return false
        }
    }
}

/// Reads the nodes of a list one after another, fragment by fragment (2.4.1 and 2.4.2).
struct OneNoteFileNodeList {
    private var next: OneNoteRange?
    private var sequence: UInt32 = 0
    private var identifier: UInt32?
    private var nodes = OneNoteByteReader([])
    /// How many nodes each list has, by its number: what follows them in a fragment was never finished.
    private let counts: [UInt32: UInt32]
    private var count: UInt32 = 0

    private static let headerMagic: UInt64 = 0xA456_7AB1_F5F7_F4C4
    private static let footerMagic: UInt64 = 0x8BC2_15C3_8233_BA4B
    /// The header, the reference to the next fragment and the footer.
    private static let headerSize = 16
    private static let nextSize = 12
    private static let footerSize = 8

    init(_ first: OneNoteRange, counts: [UInt32: UInt32]) {
        next = first
        self.counts = counts
    }

    /// Whether the list ended before the number of nodes the log gives it.
    private(set) var isCutShort = false
    /// How many fragments ended with a node that only says so.
    private var terminatorCount: UInt32 = 0

    private var expected: UInt32 {
        identifier.flatMap { counts[$0] } ?? .max
    }

    /// The next node, `nil` after the last.
    ///
    /// The document does not say whether the log counts the nodes that end a fragment (2.4.1). They are not counted here, as
    /// nodes would be missing otherwise if it does not. If it does, that many nodes at the end were never finished, or are
    /// no nodes at all: what does not read as a known one there ends the list.
    mutating func nextNode(in source: inout OneNoteSource) async throws -> OneNoteFileNode? {
        if identifier != nil, count >= expected { return nil }
        guard identifier != nil, expected - count <= terminatorCount else { return try await readNode(in: &source) }
        do {
            guard let node = try await readNode(in: &source), OneNoteFileNodeKind.isKnown(node.kind) else { return nil }
            return node
        } catch {
            return nil
        }
    }

    private mutating func readNode(in source: inout OneNoteSource) async throws -> OneNoteFileNode? {
        while true {
            if nodes.left >= 4 {
                var peek = nodes
                let header = try peek.uint32()
                let kind = header & 0x3FF
                let size = Int(header >> 10 & 0x1FFF)
                if kind == OneNoteFileNodeKind.chunkTerminator {
                    // The nodes go on in the next fragment.
                    nodes = OneNoteByteReader([])
                    terminatorCount += 1
                    continue
                }
                // Only what was never written is blank.
                if kind == 0, size == 0 { break }
                guard size >= 4 else { throw ReportedError("a node of a list in it is damaged") }
                var body = try nodes.part(size)
                try body.skip(4)
                count += 1
                let reference = OneNoteFileNodeKind.hasReference(kind)
                    ? try OneNoteFileNodeList.reference(from: &body, offsetFormat: header >> 23 & 0b11, countFormat: header >> 25 & 0b11) : nil
                return OneNoteFileNode(kind: kind, reference: reference, body: body)
            }
            guard let fragment = next else { break }
            try await load(fragment, from: &source)
            if count >= expected { return nil }
        }
        isCutShort = expected != .max && expected - count > terminatorCount
        return nil
    }

    private mutating func load(_ fragment: OneNoteRange, from source: inout OneNoteSource) async throws {
        var reader = OneNoteByteReader(try await source.bytes(fragment))
        let damaged = ReportedError("a list in it is damaged")
        guard reader.left >= OneNoteFileNodeList.headerSize + OneNoteFileNodeList.nextSize + OneNoteFileNodeList.footerSize,
            try reader.uint64() == OneNoteFileNodeList.headerMagic
        else { throw damaged }
        let list = try reader.uint32()
        // The fragments are numbered from 0, which ends a circle of them too.
        guard list == identifier ?? list, try reader.uint32() == sequence else { throw damaged }
        nodes = try reader.part(reader.left - OneNoteFileNodeList.nextSize - OneNoteFileNodeList.footerSize)
        next = OneNoteRevisionStore.reference64x32(try reader.uint64(), try reader.uint32())
        guard try reader.uint64() == OneNoteFileNodeList.footerMagic else { throw damaged }
        identifier = list
        sequence += 1
    }

    /// The reference at the start of a node, in one of its sizes (2.2.4.2). `nil` for one that refers to nothing.
    static func reference(from reader: inout OneNoteByteReader, offsetFormat: UInt32, countFormat: UInt32) throws -> OneNoteRange? {
        let offsetSize = [8, 4, 2, 4][Int(offsetFormat)]
        let countSize = [4, 8, 1, 2][Int(countFormat)]
        let offset = try reader.number(ofByteCount: offsetSize)
        let count = try reader.number(ofByteCount: countSize)
        let nothing = offsetSize == 8 ? UInt64.max : (1 << UInt64(8 * offsetSize)) - 1
        if count == 0, offset == nothing || offset == 0 { return nil }
        // The short forms count in eights.
        let (wholeOffset, overflows) = offset.multipliedReportingOverflow(by: offsetFormat >= 2 ? 8 : 1)
        let (wholeCount, countOverflows) = count.multipliedReportingOverflow(by: countFormat >= 2 ? 8 : 1)
        guard !overflows, !countOverflows else { throw ReportedError("a reference in it is damaged") }
        return OneNoteRange(offset: wholeOffset, count: wholeCount)
    }
}

/// A section on a disk.
struct OneNoteRevisionStore: Sendable {
    /// One revision of an object space (2.1.8 and 2.1.9).
    private struct Revision {
        var dependsOn: OneNoteIdentifier
        var roots: [UInt32: OneNoteIdentifier] = [:]
        var groups: [OneNoteRange] = []
        var isEncrypted: Bool
    }

    private(set) var rootSpace = OneNoteIdentifier.null
    private(set) var problems: [String] = []
    /// How many nodes each list has, from the log of transactions.
    private var counts: [UInt32: UInt32] = [:]
    /// The list of each object space.
    private var spaces: [OneNoteIdentifier: OneNoteRange] = [:]
    /// Where the files kept in the section are.
    private var files: [OneNoteGUID: OneNoteRange] = [:]

    /// The version of the format that is read, and the newest one that may be asked for (2.3.1).
    private static let formatVersion: UInt32 = 0x2A
    private static let activeRole: UInt32 = 1
    private static let encryptedDataFormat: UInt16 = 2

    static let missingRevision = "a page builds on an earlier state of it that the file does not hold, so something may be missing"
    static let fileHeader = OneNoteGUID(0xBDE3_16E7, 0x2665, 0x4511, 0xA4C4_8D4D_0B7A_9EAC)
    static let fileFooter = OneNoteGUID(0x71FB_A722, 0x0F79, 0x4A0B, 0xBB13_8992_5642_6B24)

    /// A reference of an offset of eight bytes and a size of four, `nil` when it refers to nothing (2.2.4.4).
    static func reference64x32(_ offset: UInt64, _ count: UInt32) -> OneNoteRange? {
        count == 0 && (offset == 0 || offset == .max) ? nil : OneNoteRange(offset: offset, count: UInt64(count))
    }

    /// What a CompactID stands for: the GUID in its place of `table`, and its number (2.2.2). One that names no GUID of the
    /// table is kept apart from null, so that the reader of the object finds nothing there and says so.
    static func identifier(_ reference: UInt32, table: [UInt32: OneNoteGUID]) -> OneNoteIdentifier {
        guard reference != 0 else { return .null }
        guard let guid = table[reference >> 8] else { return OneNoteIdentifier(guid: .zero, number: reference) }
        return OneNoteIdentifier(guid: guid, number: reference & 0xFF)
    }

    static func open(_ source: inout OneNoteSource) async throws -> OneNoteRevisionStore {
        var store = OneNoteRevisionStore()
        var header = OneNoteByteReader(try await source.bytes(OneNoteRange(offset: 0, count: 1024)))
        try header.skip(0x4C)
        // A later version would say here that readers of this one must not read it.
        guard try header.uint32() <= formatVersion else { throw ReportedError("it was written by a later version of OneNote, in a form that is not read") }
        try header.skip(0x10)
        let transactionCount = try header.uint32()
        try header.skip(0xA0 - 0x64)
        let log = reference64x32(try header.uint64(), try header.uint32())
        guard let root = reference64x32(try header.uint64(), try header.uint32()) else { throw ReportedError("it has no list of its pages") }

        do {
            guard let log, transactionCount > 0 else { throw ReportedError("it is empty") }
            store.counts = try await counts(of: transactionCount, in: log, source: &source)
        } catch {
            store.problems.append("its log of changes could not be read (\(ImportReport.text(describing: error))), so a change OneNote never finished may be in its notes")
        }

        var list = OneNoteFileNodeList(root, counts: store.counts)
        while let node = try await list.nextNode(in: &source) {
            var body = node.body
            switch node.kind {
            case OneNoteFileNodeKind.objectSpaceManifestRoot: store.rootSpace = try body.identifier()
            case OneNoteFileNodeKind.objectSpaceManifestList: if let reference = node.reference { store.spaces[try body.identifier()] = reference }
            case OneNoteFileNodeKind.fileDataStoreList: if let reference = node.reference { try await store.readFiles(reference, in: &source) }
            default: store.noteUnknown(node.kind)
            }
        }
        store.note(list)
        guard store.spaces[store.rootSpace] != nil else { throw ReportedError("it does not say where its pages are") }
        return store
    }

    /// How many nodes each list has after the first `transactionCount` transactions of the log (2.3.3): the last word
    /// counts, and what comes after those transactions was never finished.
    static func counts(of transactionCount: UInt32, in log: OneNoteRange, source: inout OneNoteSource) async throws -> [UInt32: UInt32] {
        var counts: [UInt32: UInt32] = [:]
        var transactionsLeft = transactionCount
        var fragment: OneNoteRange? = log
        var seen: Set<UInt64> = []
        while let range = fragment {
            guard seen.insert(range.offset).inserted, range.count >= 12 else { throw ReportedError("it is damaged") }
            var reader = OneNoteByteReader(try await source.bytes(range))
            var entries = try reader.part((reader.left - 12) / 8 * 8)
            while entries.left > 0 {
                let list = try entries.uint32()
                let count = try entries.uint32()
                if list == 1 {
                    transactionsLeft -= 1
                    if transactionsLeft == 0 { return counts }
                } else if list != 0 {
                    counts[list] = count
                }
            }
            try reader.skip(reader.left - 12)
            fragment = reference64x32(try reader.uint64(), try reader.uint32())
        }
        throw ReportedError("it ends before its last change")
    }

    /// Notes a node of a kind that no list of a section should have.
    private mutating func noteUnknown(_ kind: UInt32) {
        let problem = "a part of its lists is of a kind the published format does not have there (node \(OneNoteNumber.hexadecimal(kind)))"
        if problems.count < 20, !problems.contains(problem) { problems.append(problem) }
    }

    private mutating func note(_ list: OneNoteFileNodeList) {
        let problem = "a list in it is shorter than its log of changes says, so something may be missing"
        if list.isCutShort, !problems.contains(problem) { problems.append(problem) }
    }

    private mutating func readFiles(_ reference: OneNoteRange, in source: inout OneNoteSource) async throws {
        var list = OneNoteFileNodeList(reference, counts: counts)
        while let node = try await list.nextNode(in: &source) {
            var body = node.body
            guard node.kind == OneNoteFileNodeKind.fileDataStoreObject else {
                noteUnknown(node.kind)
                continue
            }
            if let reference = node.reference { files[try body.guid()] = reference }
        }
        note(list)
    }

    // MARK: Object spaces

    /// The current revision of the object space `identifier`: its own objects over those of the revisions it depends on.
    mutating func objectSpace(_ identifier: OneNoteIdentifier, in source: inout OneNoteSource) async throws -> OneNoteObjectSpace? {
        guard let manifest = spaces[identifier] else { return nil }
        var manifestList = OneNoteFileNodeList(manifest, counts: counts)
        var revisionList: OneNoteRange?
        while let node = try await manifestList.nextNode(in: &source) {
            switch node.kind {
            // The last one counts (2.1.6).
            case OneNoteFileNodeKind.revisionManifestList: revisionList = node.reference
            case OneNoteFileNodeKind.objectSpaceManifestStart: break
            default: noteUnknown(node.kind)
            }
        }
        note(manifestList)
        guard let revisionList else { throw ReportedError("it has no list of its revisions") }
        var (revisions, active) = try await readRevisions(revisionList, in: &source)

        var chain: [Revision] = []
        while let current = active, let revision = revisions.removeValue(forKey: current) {
            chain.append(revision)
            active = revision.dependsOn.isNull ? nil : revision.dependsOn
        }
        guard !chain.isEmpty else { throw ReportedError("none of its revisions is the current one") }
        if active != nil, !problems.contains(OneNoteRevisionStore.missingRevision) { problems.append(OneNoteRevisionStore.missingRevision) }

        var space = OneNoteObjectSpace()
        space.isEncrypted = chain.contains { $0.isEncrypted }
        if space.isEncrypted { return space }
        for revision in chain.reversed() {
            for (role, object) in revision.roots { space.roots[role] = object }
            for group in revision.groups { try await readGroup(group, into: &space, in: &source) }
        }
        return space
    }

    /// The revisions of an object space, and which is the active one of the default context (2.1.10 to 2.1.12).
    private mutating func readRevisions(_ reference: OneNoteRange, in source: inout OneNoteSource) async throws
        -> (revisions: [OneNoteIdentifier: Revision], active: OneNoteIdentifier?)
    {
        var revisions: [OneNoteIdentifier: Revision] = [:]
        var active: OneNoteIdentifier?
        var current: OneNoteIdentifier?
        func label(_ revision: OneNoteIdentifier, role: UInt32, context: OneNoteIdentifier) {
            // The last one given a role in a context has it.
            if role == OneNoteRevisionStore.activeRole, context.isNull { active = revision }
        }
        var list = OneNoteFileNodeList(reference, counts: counts)
        while let node = try await list.nextNode(in: &source) {
            var body = node.body
            switch node.kind {
            case OneNoteFileNodeKind.revisionManifestStart, OneNoteFileNodeKind.revisionManifestStartInContext:
                let revision = try body.identifier()
                let dependsOn = try body.identifier()
                let role = try body.uint32()
                let dataFormat = try body.uint16()
                revisions[revision] = Revision(dependsOn: dependsOn, isEncrypted: dataFormat == OneNoteRevisionStore.encryptedDataFormat)
                current = revision
                label(revision, role: role, context: node.kind == OneNoteFileNodeKind.revisionManifestStart ? .null : try body.identifier())
            case OneNoteFileNodeKind.revisionManifestEnd: current = nil
            case OneNoteFileNodeKind.revisionRole: label(try body.identifier(), role: try body.uint32(), context: .null)
            case OneNoteFileNodeKind.revisionRoleInContext:
                let revision = try body.identifier()
                let role = try body.uint32()
                label(revision, role: role, context: try body.identifier())
            case OneNoteFileNodeKind.rootObjectReference:
                let object = try body.identifier()
                let role = try body.uint32()
                if let current { revisions[current]?.roots[role] = object }
            case OneNoteFileNodeKind.objectGroupList: if let current, let reference = node.reference { revisions[current]?.groups.append(reference) }
            case OneNoteFileNodeKind.encryptionData: if let current { revisions[current]?.isEncrypted = true }
            case OneNoteFileNodeKind.revisionManifestListStart, OneNoteFileNodeKind.objectGroupStart, OneNoteFileNodeKind.objectGroupEnd,
                OneNoteFileNodeKind.dependencyOverrides, OneNoteFileNodeKind.dataSignature:
                break
            default: noteUnknown(node.kind)
            }
        }
        note(list)
        return (revisions, active)
    }

    /// Adds the objects of a group to `space` (2.1.13).
    private mutating func readGroup(_ reference: OneNoteRange, into space: inout OneNoteObjectSpace, in source: inout OneNoteSource) async throws {
        var list = OneNoteFileNodeList(reference, counts: counts)
        space.tables.append([:])
        while let node = try await list.nextNode(in: &source) {
            var body = node.body
            let place = space.tables.count - 1
            switch node.kind {
            case OneNoteFileNodeKind.globalIdentifierTableStart: if !space.tables[place].isEmpty { space.tables.append([:]) }
            case OneNoteFileNodeKind.globalIdentifierTableEntry: space.tables[place][try body.uint32()] = try body.guid()
            case OneNoteFileNodeKind.objectDeclaration, OneNoteFileNodeKind.objectDeclarationLargeCount, OneNoteFileNodeKind.readOnlyObjectDeclaration,
                OneNoteFileNodeKind.readOnlyObjectDeclarationLargeCount:
                let identifier = OneNoteRevisionStore.identifier(try body.uint32(), table: space.tables[place])
                let kind = try body.uint32()
                space.objects[identifier] = OneNoteObject(kind: kind, content: node.reference.map { .properties($0, table: place) } ?? .none)
            case OneNoteFileNodeKind.fileDataDeclaration, OneNoteFileNodeKind.fileDataDeclarationLargeCount:
                let identifier = OneNoteRevisionStore.identifier(try body.uint32(), table: space.tables[place])
                let kind = try body.uint32()
                try body.skip(node.kind == OneNoteFileNodeKind.fileDataDeclaration ? 1 : 4)
                let name = try body.text(ofUnitCount: Int(try body.uint32()))
                space.objects[identifier] = OneNoteObject(kind: kind, content: .file(try await file(named: name, in: &source)))
            case OneNoteFileNodeKind.objectGroupStart, OneNoteFileNodeKind.objectGroupEnd, OneNoteFileNodeKind.globalIdentifierTableEnd,
                OneNoteFileNodeKind.dependencyOverrides, OneNoteFileNodeKind.dataSignature:
                break
            default: noteUnknown(node.kind)
            }
        }
        note(list)
    }

    /// Where the file is that a declaration names (2.5.27): `<ifndf>` and a GUID, or `<file>` and a name.
    private func file(named name: String, in source: inout OneNoteSource) async throws -> OneNoteStoredFile {
        if name.hasPrefix("<file>") { return .beside(String(name.dropFirst(6))) }
        if name.hasPrefix("<invfdo>") { return .missing("OneNote itself had marked its data as not valid") }
        guard name.hasPrefix("<ifndf>"), let guid = OneNoteGUID(name.dropFirst(7)) else { return .missing("the section names it in an unknown way") }
        guard let stored = files[guid] else { return .missing("the section's file does not hold its data") }
        do {
            // A FileDataStoreObject: a header of 36 bytes, the data, and a footer (2.6.13).
            guard stored.count >= 52, source.holds(stored) else { return .missing("its data is damaged") }
            var header = try await source.reader(at: stored.offset, upTo: 36)
            guard try header.guid() == OneNoteRevisionStore.fileHeader else { return .missing("its data is damaged") }
            let count = try header.uint64()
            guard count <= stored.count - 52 else { return .missing("its data is damaged") }
            return .inside(OneNoteRange(offset: stored.offset + 36, count: count))
        } catch {
            return .missing(ImportReport.text(describing: error))
        }
    }
}

/// Numbers of the format as its documents write them.
enum OneNoteNumber {
    static func hexadecimal(_ number: UInt32) -> String {
        "0x" + String(number, radix: 16, uppercase: true)
    }
}
