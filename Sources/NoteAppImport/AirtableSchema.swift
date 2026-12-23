/**
 * File: AirtableSchema.swift
 * --------------------------
 * Layer: Note apps
 * Description: An Airtable base's tables, fields and views as its API describes them, how the values of each type of field
 *              are written, and the name each field has as a property.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore

/// Airtable's identifiers (`appLkNDICXNqxSDhG`), which addresses are made of.
enum AirtableIdentifier {
    /// The identifier `value` holds, `nil` for anything that is not letters and digits alone.
    static func read(_ value: JSONValue?) -> String? {
        guard let text = value?.string, !text.isEmpty, text.utf8.allSatisfy(isLetterOrDigit) else { return nil }
        return text
    }

    /// Whether `text` has the form of a record's identifier (`rec` and fourteen letters and digits).
    static func isRecord(_ text: String) -> Bool {
        text.hasPrefix("rec") && text.utf8.count == 17 && text.utf8.allSatisfy(isLetterOrDigit)
    }

    private static func isLetterOrDigit(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"): return true
        default: return false
        }
    }
}

/// A base the token reaches.
public struct AirtableBase: Equatable, Sendable {
    public var identifier: String
    public var name: String

    init?(_ json: JSONValue) {
        guard let identifier = AirtableIdentifier.read(json["id"]) else { return nil }
        self.identifier = identifier
        name = json["name"]?.string ?? ""
    }
}

/// A table of a base.
public struct AirtableTable: Sendable {
    public var identifier: String
    public var name: String
    var hasDescription: Bool
    /// The fields in the table's order, the primary field among them.
    var fields: [AirtableField]
    /// The index of the field that names each record, `nil` for a table without fields.
    var primaryFieldIndex: Int?
    var views: [AirtableView]

    init?(_ json: JSONValue) {
        guard let identifier = AirtableIdentifier.read(json["id"]) else { return nil }
        self.identifier = identifier
        name = json["name"]?.string ?? ""
        hasDescription = !(json["description"]?.string ?? "").isEmpty
        var fields: [AirtableField] = []
        var known: Set<String> = []
        for value in json["fields"]?.elements ?? [] {
            if let field = AirtableField(value), known.insert(field.identifier).inserted { fields.append(field) }
        }
        AirtableField.nameProperties(of: &fields)
        self.fields = fields
        let primary = json["primaryFieldId"]?.string
        primaryFieldIndex = fields.firstIndex { $0.identifier == primary } ?? (fields.isEmpty ? nil : 0)
        views = (json["views"]?.elements ?? []).map { AirtableView($0) }
    }

    var primaryField: AirtableField? {
        primaryFieldIndex.map { fields[$0] }
    }

    /// The fields other than the primary one.
    var otherFields: [AirtableField] {
        fields.indices.filter { $0 != primaryFieldIndex }.map { fields[$0] }
    }

    /// The field whose text is the notes' own: the one rich text of the table, or, in a table without any, its one long
    /// text. `nil` when there are several, none of which stands for the note more than another.
    var bodyField: AirtableField? {
        let rich = otherFields.filter { $0.type == "richText" }
        let candidates = rich.isEmpty ? otherFields.filter { $0.type == "multilineText" } : rich
        return candidates.count == 1 ? candidates[0] : nil
    }
}

/// A view of a table: its name, its type, and, for a grid, the fields it shows. Airtable gives nothing else of it.
struct AirtableView: Sendable {
    var name: String
    var type: String
    var visibleFieldIdentifiers: [String]?

    init(_ json: JSONValue) {
        name = json["name"]?.string ?? ""
        type = json["type"]?.string ?? ""
        if case .array(let identifiers)? = json["visibleFieldIds"] { visibleFieldIdentifiers = identifiers.compactMap { $0.string } }
    }
}

/// How the values of a field are written.
indirect enum AirtableValueKind: Equatable, Sendable {
    case text
    case number
    case checkbox
    /// A day without a time.
    case day
    /// The day a moment falls on in the person's time zone.
    case dayOfMoment
    case moment
    case person
    case barcode
    case button
    case generatedText
    case records
    case attachments
    /// Several values of one kind.
    case list(AirtableValueKind)
    /// A value whose own form says what it is: the result of a formula Airtable does not describe, or a type of field the
    /// importer does not know.
    case unknown
}

/// A field of a table.
struct AirtableField: Sendable {
    var identifier: String
    var name: String
    /// Airtable's name of the type, empty when it gives none.
    var type: String
    var options: JSONValue
    var hasDescription: Bool
    var kind: AirtableValueKind
    /// The property the field's values are written in.
    var propertyName: String

    init?(_ json: JSONValue) {
        guard let identifier = json["id"]?.string, !identifier.isEmpty else { return nil }
        self.identifier = identifier
        name = (json["name"]?.string ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        type = json["type"]?.string ?? ""
        options = json["options"] ?? .null
        hasDescription = !(json["description"]?.string ?? "").isEmpty
        kind = AirtableField.kind(ofType: type, options: options)
        propertyName = name
    }

    /// The kind of the values of a field of `type`. A computed field has the kind of its result, which Airtable describes
    /// as a field of its own.
    static func kind(ofType type: String, options: JSONValue) -> AirtableValueKind {
        let result = options["result"]
        func kindOfResult() -> AirtableValueKind {
            guard let result, let type = result["type"]?.string else { return .unknown }
            return kind(ofType: type, options: result["options"] ?? .null)
        }
        switch type {
        case "singleLineText", "multilineText", "richText", "email", "url", "phoneNumber", "singleSelect", "externalSyncSource": return .text
        case "number", "currency", "percent", "duration", "rating", "autoNumber", "count": return .number
        case "checkbox": return .checkbox
        case "date": return .day
        case "dateTime": return .moment
        case "createdTime", "lastModifiedTime": return result?["type"]?.string == "date" ? .dayOfMoment : .moment
        case "singleCollaborator", "createdBy", "lastModifiedBy": return .person
        case "multipleCollaborators": return .list(.person)
        case "multipleSelects": return .list(.text)
        case "multipleRecordLinks": return .records
        case "multipleAttachments": return .attachments
        case "barcode": return .barcode
        case "button": return .button
        case "aiText": return .generatedText
        case "formula", "rollup": return kindOfResult()
        case "multipleLookupValues":
            // A lookup of a field of several values gives them all in one list.
            switch kindOfResult() {
            case .list(let element): return .list(element)
            case .records: return .records
            case .attachments: return .attachments
            case let element: return .list(element)
            }
        default: return .unknown
        }
    }

    /// The type of the property, `nil` when each value says its own.
    var propertyType: PropertyType? {
        if isTags { return .tags }
        switch kind {
        case .text, .person, .barcode, .button, .generatedText: return .text
        case .number: return .number
        case .checkbox: return .checkbox
        case .day, .dayOfMoment: return .date
        case .moment: return .datetime
        case .records, .attachments, .list: return .multitext
        case .unknown: return nil
        }
    }

    /// Whether the field's options are the notes' tags: a select called Tags.
    var isTags: Bool {
        propertyName == "tags"
    }

    /// Properties with a meaning of their own in a vault, which a field that happens to have such a name must not take.
    private static let reservedNames: Set<String> = ["title", "alias", "aliases", "tag", "tags", "cssclass", "cssclasses", AirtableAPIImporter.identifierProperty]

    /// Gives each field its property: its name on one line, one without a name numbered, a name that means something else
    /// in a vault marked as a field's, and a second field of the same name told apart.
    static func nameProperties(of fields: inout [AirtableField]) {
        var taken = VaultFolderNames(existingNames: ["tags"])
        let tagsIndex = fields.firstIndex { ["multipleSelects", "singleSelect"].contains($0.type) && $0.name.lowercased() == "tags" }
        for index in fields.indices {
            if index == tagsIndex {
                fields[index].propertyName = "tags"
                continue
            }
            var name = fields[index].name
            if name.isEmpty { name = "Field \(index + 1)" }
            if reservedNames.contains(name.lowercased()) { name += " (field)" }
            fields[index].propertyName = taken.claim(stem: name)
        }
    }
}
