/**
 * File: AirtableCellReader.swift
 * ------------------------------
 * Layer: Note apps
 * Description: An Airtable record's cells written as Obsidian properties of the types their fields have, its links and
 *              attachments as wiki links, and its long text as Markdown, what could not be kept noted for the report.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore

/// An attachment as a cell holds it.
struct AirtableAttachment: Sendable {
    /// Airtable's identifier, the address where it gives none.
    var key: String
    var url: String
    var name: String

    /// The attachment `value` is, `nil` for any other value.
    init?(_ value: JSONValue) {
        guard let url = value["url"]?.string, value["filename"] != nil || value["size"] != nil else { return nil }
        self.url = url
        key = value["id"]?.string ?? url
        var name = value["filename"]?.string ?? ""
        if name.isEmpty { name = "Attachment" }
        // A picture without an extension is shown by no app.
        if ImportSession.cleanedFileName(name).pathExtension == nil, let mediaType = value["type"]?.string {
            let known = MediaType.pathExtension(of: mediaType)
            if known != "bin" { name += "." + known }
        }
        self.name = name
    }

    /// The attachments a cell holds, those of a lookup included.
    static func all(in cell: JSONValue) -> [AirtableAttachment] {
        if let attachment = AirtableAttachment(cell) { return [attachment] }
        return cell.elements.flatMap { all(in: $0) }
    }
}

/// Reads the cells of a table's records.
struct AirtableCellReader {
    /// The link to each record's note, by the record's identifier.
    var recordLinks: [String: String] = [:]
    /// The link to each attachment downloaded, by its key.
    var attachmentLinks: [String: String] = [:]
    /// What was simplified or left out in the records read since it was last emptied.
    var findings = ReaderFindings()

    /// The property a cell is written as, `nil` for an empty one.
    mutating func property(_ cell: JSONValue, of field: AirtableField, session: inout ImportSession) -> PropertyValue? {
        if field.isTags {
            let tags = session.tags(texts(cell, kind: .text, of: field, session: &session))
            return tags.isEmpty ? nil : .list(tags)
        }
        switch (field.kind, cell) {
        case (.checkbox, .bool(let isChecked)), (.unknown, .bool(let isChecked)): return .checkbox(isChecked)
        case (.number, .number(let number)), (.unknown, .number(let number)): return .number(number)
        case (.day, .string(let text)), (.dayOfMoment, .string(let text)), (.moment, .string(let text)):
            if let date = date(text, kind: field.kind, session: &session) { return .date(date) }
        case (.list, _), (.records, _), (.attachments, _), (.unknown, .array):
            let items = texts(cell, kind: field.kind, of: field, session: &session)
            return items.isEmpty ? nil : .list(items)
        default: break
        }
        // Text, and a value of another form than its field's type has.
        let text = texts(cell, kind: field.kind, of: field, session: &session).joined(separator: ", ")
        return text.isEmpty ? nil : .text(text)
    }

    /// A record's title, from the cell of its primary field.
    mutating func title(_ cell: JSONValue, of field: AirtableField, session: inout ImportSession) -> String {
        let text = texts(cell, kind: field.kind, of: field, session: &session).joined(separator: ", ")
        switch field.kind {
        // `2024-03-01T14:30:00` reads as 2024-03-01 14:30.
        case .moment where text.utf8.count == 19: return String(text.replacingEvery("T", with: " ").dropLast(3))
        default: return text
        }
    }

    /// Each value of a cell as text, empty ones left out.
    private mutating func texts(_ cell: JSONValue, kind: AirtableValueKind, of field: AirtableField, session: inout ImportSession) -> [String] {
        var element = kind
        if case .list(let kind) = kind { element = kind }
        if case .array(let values) = cell {
            var texts: [String] = []
            for value in values { texts += self.texts(value, kind: element, of: field, session: &session) }
            return texts
        }
        guard let text = text(cell, kind: element, of: field, session: &session), !text.isEmpty else { return [] }
        return [text]
    }

    /// One value as text, `nil` for none and for one that cannot be written, which is noted.
    private mutating func text(_ value: JSONValue, kind: AirtableValueKind, of field: AirtableField, session: inout ImportSession) -> String? {
        switch value {
        case .null, .array: return nil
        case .bool(let flag): return flag ? "true" : "false"
        case .number(let number): return number
        case .string(let text):
            switch kind {
            case .records: return recordLink(text, of: field)
            case .day, .dayOfMoment, .moment: return date(text, kind: kind, session: &session) ?? text
            default: return AirtableText.withoutMentionMarks(text)
            }
        case .object(let members):
            // The result of a formula that failed (`{"error": "#ERROR!"}`), or a number JSON has no form for
            // (`{"specialValue": "NaN"}`).
            if members.count == 1, ["error", "specialValue"].contains(members[0].key) {
                findings.add(.leftOut, "a result of “\(field.name)” that is no value (\(members[0].value.string ?? "error")) was left out")
                return nil
            }
            if let attachment = AirtableAttachment(value) { return attachmentLinks[attachment.key] ?? attachment.name }
            if kind == .records, let record = value["id"]?.string { return recordLink(record, of: field) }
            if kind == .generatedText {
                if let text = value["value"]?.string, !text.isEmpty { return text }
                if value["state"]?.string == "error" { findings.add(.leftOut, "“\(field.name)” holds no text where Airtable failed to generate it") }
                return nil
            }
            if kind == .button {
                if let address = value["url"]?.string { return address }
                findings.add(.leftOut, "a button of “\(field.name)” that opens no address was left out")
                return nil
            }
            for key in ["name", "text", "email", "value", "label", "url", "id"] {
                if let text = value[key]?.string ?? value[key]?.numberText, !text.isEmpty { return text }
            }
            findings.add(.leftOut, "a value of “\(field.name)” in a form the importer does not know was left out")
            return nil
        }
    }

    private mutating func recordLink(_ identifier: String, of field: AirtableField) -> String? {
        if let link = recordLinks[identifier] { return link }
        guard AirtableIdentifier.isRecord(identifier) else { return identifier }
        findings.add(.leftOut, "a link of “\(field.name)” to a record the import does not hold was left out")
        return nil
    }

    /// The day or the moment `text` is, as a property writes it, `nil` when it is neither.
    private func date(_ text: String, kind: AirtableValueKind, session: inout ImportSession) -> String? {
        if kind == .day { return CivilDateTime.reading(iso8601: text)?.dateTime.dateText }
        guard case .date(let date)? = session.dateTime(iso8601: text) else { return nil }
        return kind == .dayOfMoment ? String(date.prefix(10)) : date
    }
}

/// Airtable's long texts as Markdown.
enum AirtableText {
    /// The Markdown of a rich text. Airtable writes a check box without the list marker Markdown needs before it
    /// (`[x] Done`), and a mention as a tag of its own.
    static func markdown(ofRichText text: String) -> String {
        var isInCode = false
        var lines: [String] = []
        for line in withoutMentionMarks(ExportText.withLineFeeds(text)).split(separator: "\n", omittingEmptySubsequences: false) {
            let content = line.drop { $0 == " " || $0 == "\t" }
            if content.hasPrefix("```") { isInCode.toggle() }
            let mark = content.prefix(3).lowercased()
            if !isInCode, mark == "[ ]" || mark == "[x]", content.count == 3 || content.dropFirst(3).first == " " {
                lines.append(String(line[..<content.startIndex]) + "- " + mark + String(content.dropFirst(3)))
            } else {
                lines.append(String(line))
            }
        }
        return lines.joined(separator: "\n").trimming { $0 == "\n" }
    }

    /// The Markdown of a plain long text, which reads as written: its paragraphs apart, its lines kept.
    static func markdown(ofPlainText text: String) -> String {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        func end() {
            if !paragraph.isEmpty { blocks.append(.paragraph(PlainText.inlines(paragraph.joined(separator: "\n")))) }
            paragraph = []
        }
        for line in withoutMentionMarks(ExportText.withLineFeeds(text)).split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingSpaces()
            if trimmed.isEmpty { end() } else { paragraph.append(trimmed) }
        }
        end()
        return MarkdownWriter.markdown(for: blocks)
    }

    /// `text` with each mention (`<airtable:mention id="…">@Alex</airtable:mention>`) as the words it shows.
    static func withoutMentionMarks(_ text: String) -> String {
        let pieces = text.pieces(separatedBy: "<airtable:mention")
        guard pieces.count > 1 else { return text }
        var result = pieces[0]
        for piece in pieces.dropFirst() {
            guard let end = piece.firstIndex(of: ">") else {
                result += "<airtable:mention" + piece
                continue
            }
            result += piece[piece.index(after: end)...].replacingEvery("</airtable:mention>", with: "")
        }
        return result
    }
}
