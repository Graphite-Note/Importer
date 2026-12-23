/**
 * File: AppleNotesTable.swift
 * ---------------------------
 * Layer: Note apps
 * Description: The tables and galleries of Apple's Notes, read from the message of objects that name each other by which
 *              Notes merges changes made on several devices: the rows and columns in their order, the cells' texts, the
 *              attachments of a gallery.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore

/// The objects of a message that Notes merges: each names others by their place in the list, their kinds, the names of
/// their parts and the identifiers they stand for by their place in lists of their own.
///
/// Objects may name each other in circles. Nothing here follows them further than the form of a table or a gallery goes.
private struct MergeableObjects {
    private var objects: [ProtobufMessage] = []
    private var partNames: [String] = []
    private var kinds: [String] = []
    private var identifiers: [[UInt8]] = []

    /// The most objects read: a crafted message could name millions in a few bytes each.
    private static let maximumCount = 1_000_000

    init(_ message: ProtobufMessage) throws {
        guard let data = message.message(2)?.message(3) else { throw ReportedError("it is not in the form this importer knows") }
        var reader = data.fields
        var count = 0
        while let field = reader.next() {
            count += 1
            guard count <= MergeableObjects.maximumCount else { throw ReportedError("it holds more parts than a table has") }
            guard case .bytes(let bytes) = field.value else { continue }
            switch field.number {
            case 3: objects.append(ProtobufMessage(bytes))
            case 4: partNames.append(String(decoding: bytes, as: UTF8.self))
            case 5: kinds.append(String(decoding: bytes, as: UTF8.self))
            case 6: identifiers.append(Array(bytes))
            default: break
            }
        }
        guard !reader.isDamaged else { throw ReportedError("it is damaged") }
    }

    /// The parts of the first object whose kind ends in `kind`, by their names: each the reference to its value.
    func parts(ofFirst kind: String) -> [String: ProtobufMessage]? {
        for object in objects {
            guard let map = object.message(13), let number = map.last(1)?.integer, kinds.indices.contains(number), kinds[number].hasSuffix(kind) else { continue }
            return parts(of: map)
        }
        return nil
    }

    private func parts(of map: ProtobufMessage) -> [String: ProtobufMessage] {
        var parts: [String: ProtobufMessage] = [:]
        var reader = map.fields
        while let field = reader.next() {
            // The first name may be left out of its message, being number 0.
            guard field.number == 3, let entry = field.message, let value = entry.message(2) else { continue }
            let name = entry.last(1)?.integer ?? 0
            if partNames.indices.contains(name) { parts[partNames[name]] = value }
        }
        return parts
    }

    /// The place in the list of objects a reference names.
    func place(_ reference: ProtobufMessage) -> Int? {
        guard let number = reference.last(6)?.integer, objects.indices.contains(number) else { return nil }
        return number
    }

    /// The object a reference names.
    func object(_ reference: ProtobufMessage?) -> ProtobufMessage? {
        reference.flatMap { place($0) }.map { objects[$0] }
    }

    /// The identifier a reference names, through an object that holds its place in the list of identifiers.
    func identifier(_ reference: ProtobufMessage) -> [UInt8]? {
        guard let map = object(reference)?.message(13), let value = parts(of: map)["UUIDIndex"] else { return nil }
        let number = value.last(2)?.integer ?? 0
        return identifiers.indices.contains(number) ? identifiers[number] : nil
    }

    /// The text a reference holds, or that of the object it names.
    func text(_ reference: ProtobufMessage) -> String? {
        var reference = reference
        for _ in 0..<3 {
            if let text = reference.last(4)?.text { return text }
            guard let object = object(reference) else { return nil }
            if let inner = object.message(1)?.message(2) {
                reference = inner
            } else if let map = object.message(13), let inner = parts(of: map)["self"] {
                reference = inner
            } else {
                return nil
            }
        }
        return nil
    }

    /// The pairs of a dictionary: the references of each key and value.
    func pairs(of dictionary: ProtobufMessage?) -> [(key: ProtobufMessage, value: ProtobufMessage)] {
        var pairs: [(key: ProtobufMessage, value: ProtobufMessage)] = []
        guard var reader = dictionary?.fields else { return [] }
        while let field = reader.next() {
            if field.number == 1, let pair = field.message, let key = pair.message(1), let value = pair.message(2) { pairs.append((key, value)) }
        }
        return pairs
    }

    /// The texts of the objects a list names, in its order. Without a list, those of all objects in theirs.
    func listedTexts() -> [String] {
        var texts: [String] = []
        for object in objects {
            guard var reader = object.message(5)?.fields else { continue }
            while let field = reader.next() {
                if field.number == 1, let reference = field.message?.message(2), let text = text(reference) { texts.append(text) }
            }
            if !texts.isEmpty { return texts }
        }
        for object in objects {
            if let map = object.message(13), let reference = parts(of: map)["self"], let text = reference.last(4)?.text { texts.append(text) }
        }
        return texts
    }
}

/// A table of Notes: its cells' texts, row by row.
struct AppleNotesTable: Sendable {
    /// The cells of each row, `nil` for a cell nothing was written in.
    var rows: [[AppleNotesText?]]
    /// Whether its first column is on the right.
    var runsRightToLeft: Bool

    /// More cells than any table a person makes, few enough to hold: the rows and columns of a crafted one multiply.
    private static let maximumCellCount = 500_000

    /// The table the message holds.
    init(_ message: ProtobufMessage, findings: inout ReaderFindings) throws {
        let objects = try MergeableObjects(message)
        guard let parts = objects.parts(ofFirst: "ICTable"), let rowSet = objects.object(parts["crRows"])?.message(16),
            let columnSet = objects.object(parts["crColumns"])?.message(16)
        else { throw ReportedError("it is not in the form this importer knows") }
        let (rowPlaces, rowCount) = AppleNotesTable.places(in: rowSet, objects: objects)
        let (columnPlaces, columnCount) = AppleNotesTable.places(in: columnSet, objects: objects)
        guard rowCount.multipliedReportingOverflow(by: columnCount).overflow == false, rowCount * columnCount <= AppleNotesTable.maximumCellCount else {
            throw ReportedError("it names more cells than a table has")
        }
        rows = Array(repeating: Array(repeating: nil, count: columnCount), count: rowCount)
        runsRightToLeft = parts["crTableColumnDirection"].flatMap { objects.text($0) }?.hasSuffix("RightToLeft") ?? false
        // Each cell's text is an object of its own. One named twice would be a crafted table's way to write itself many times.
        var seen: Set<Int> = []
        for (columnReference, cellsReference) in objects.pairs(of: objects.object(parts["cellColumns"])?.message(6)) {
            guard let column = objects.identifier(columnReference).flatMap({ columnPlaces[$0] }), let place = objects.place(cellsReference),
                seen.insert(place).inserted
            else { continue }
            for (rowReference, textReference) in objects.pairs(of: objects.object(cellsReference)?.message(6)) {
                guard let row = objects.identifier(rowReference).flatMap({ rowPlaces[$0] }), let place = objects.place(textReference),
                    seen.insert(place).inserted, let text = objects.object(textReference)?.message(10)
                else { continue }
                rows[row][column] = AppleNotesText(text, findings: &findings)
            }
        }
    }

    /// The place of each row, or column, of an ordered set, by the identifiers that stand for it, and how many there are.
    ///
    /// The set lists an identifier for each place a row was put at (its `array`), of which those among its `elements` were
    /// not taken out since, and says in its `contents` which row each stands for. A row moved on two devices at once may be
    /// listed twice: the first place holds.
    private static func places(in set: ProtobufMessage, objects: MergeableObjects) -> (places: [[UInt8]: Int], count: Int) {
        guard let ordering = set.message(1) else { return ([:], 0) }
        var listed: [[UInt8]] = []
        if var reader = ordering.message(1)?.fields {
            while let field = reader.next() {
                if field.number == 2, case .bytes(let identifier)? = field.message?.last(2)?.value { listed.append(Array(identifier)) }
            }
        }
        var standsFor: [[UInt8]: [UInt8]] = [:]
        for (key, value) in objects.pairs(of: ordering.message(2)) {
            if let place = objects.identifier(key), let row = objects.identifier(value) { standsFor[place] = row }
        }
        let kept = Set(objects.pairs(of: set.message(2)).compactMap { objects.identifier($0.key) })
        var places: [[UInt8]: Int] = [:]
        var count = 0
        for identifier in listed {
            let row = standsFor[identifier] ?? identifier
            guard kept.contains(identifier) || kept.contains(row) else { continue }
            guard places[row] == nil, places[identifier] == nil else { continue }
            places[row] = count
            places[identifier] = count
            count += 1
        }
        return (places, count)
    }
}

enum AppleNotesGallery {
    /// The identifiers of a gallery's attachments, in capitals, in their order.
    static func attachments(in message: ProtobufMessage) throws -> [String] {
        try MergeableObjects(message).listedTexts().map { $0.uppercased() }
    }
}
