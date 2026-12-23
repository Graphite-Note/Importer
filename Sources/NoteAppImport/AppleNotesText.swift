/**
 * File: AppleNotesText.swift
 * --------------------------
 * Layer: Note apps
 * Description: The text of a note of Apple's Notes with its styles, read from its message into paragraphs of pieces that
 *              have one style each.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore

/// A text of Notes: that of a note, or of a table's cell.
///
/// The message holds the text (field 2) and its runs (field 5), each a length in UTF-16 units and a style. A paragraph's
/// style is written in each of its runs. An attachment is the character U+FFFC with a run of its own that names it.
struct AppleNotesText: Equatable, Sendable {
    enum ParagraphKind: Equatable, Sendable {
        case title, heading, subheading, body, monospaced, bulleted, numbered
        case check(isDone: Bool)
        /// A kind this importer does not know, by its number.
        case unknown(Int)

        var isListItem: Bool {
            switch self {
            case .bulleted, .numbered, .check: return true
            default: return false
            }
        }
    }

    struct ParagraphStyle: Equatable, Sendable {
        var kind = ParagraphKind.body
        /// How far it is indented, the level of a list's item.
        var indent = 0
        /// How many quotes it is inside.
        var quoteLevel = 0
        /// The number the list starts at, 0 when the message says none.
        var firstNumber = 0
        var isAligned = false
    }

    struct CharacterStyle: Equatable, Sendable {
        var isBold = false
        var isItalic = false
        var isUnderlined = false
        var isStruckOut = false
        /// Above the line when positive, below it when negative.
        var baseline = 0
        /// The number of its highlight, 0 for none.
        var highlight = 0
        /// Its color, `nil` for the page's own.
        var color: String?
        var link: String?
        var attachment: Attachment?
    }

    struct Attachment: Equatable, Sendable {
        /// The attachment's identifier, in capitals.
        var identifier: String
        var type: String
    }

    struct Piece: Equatable, Sendable {
        var text: String
        var style: CharacterStyle
    }

    struct Paragraph: Equatable, Sendable {
        var style: ParagraphStyle
        var pieces: [Piece]

        /// Its text without its attachments.
        var plainText: String {
            pieces.map { $0.text }.joined().replacingEvery("\u{FFFC}", with: "")
        }

        /// Whether it holds nothing but text: no attachment and no link.
        var isPlain: Bool {
            pieces.allSatisfy { $0.style.attachment == nil && $0.style.link == nil }
        }
    }

    private(set) var paragraphs: [Paragraph] = []
    /// The attachments, in the order the text shows them.
    private(set) var attachments: [Attachment] = []

    /// The most runs read, far more than a note a person writes has: each takes memory a crafted message could multiply.
    private static let maximumRunCount = 1_000_000

    /// The text of the message a note's row holds: the document (field 2), its note (field 3).
    static func ofNote(_ message: ProtobufMessage, findings: inout ReaderFindings) throws -> AppleNotesText {
        guard let note = message.message(2)?.message(3) else { throw ReportedError("it is not in the form this importer knows") }
        return AppleNotesText(note, findings: &findings)
    }

    /// The text of `message`. What no style reaches is plain text.
    init(_ message: ProtobufMessage, findings: inout ReaderFindings) {
        guard case .bytes(let textBytes)? = message.last(2)?.value else { return }
        let units = Array(String(decoding: textBytes, as: UTF8.self).utf16)
        var position = 0
        /// Where the runs so far end by their lengths.
        var runEnd = 0
        var runCount = 0
        var paragraph = Paragraph(style: ParagraphStyle(), pieces: [])
        var hasStyle = false

        /// Adds the units up to `end`, all of one style, ending a paragraph at each line end.
        func add(upTo end: Int, paragraphStyle: ParagraphStyle, style: CharacterStyle) {
            var start = position
            while start < end {
                if !hasStyle {
                    paragraph.style = paragraphStyle
                    hasStyle = true
                }
                let lineEnd = units[start..<end].firstIndex(of: 0x0A)
                let pieceEnd = lineEnd ?? end
                if pieceEnd > start { paragraph.pieces.append(Piece(text: String(decoding: units[start..<pieceEnd], as: UTF16.self), style: style)) }
                start = pieceEnd
                if lineEnd != nil {
                    paragraphs.append(paragraph)
                    paragraph = Paragraph(style: ParagraphStyle(), pieces: [])
                    hasStyle = false
                    start += 1
                }
            }
            position = max(position, end)
        }

        var reader = message.fields
        while runEnd < units.count, let field = reader.next() {
            guard field.number == 5, let run = field.message else { continue }
            runCount += 1
            guard runCount <= AppleNotesText.maximumRunCount else {
                findings.add(.simplified, "the styles after the first million of the note's were left out")
                break
            }
            let length = run.last(1)?.integer ?? 0
            guard length > 0 else { continue }
            let (paragraphStyle, style) = AppleNotesText.styles(of: run, findings: &findings)
            if let attachment = style.attachment { attachments.append(attachment) }
            runEnd += min(length, units.count - runEnd)
            // A character of two units belongs whole to the run it starts in.
            let isInsideCharacter = runEnd < units.count && UTF16.isTrailSurrogate(units[runEnd]) && UTF16.isLeadSurrogate(units[runEnd - 1])
            add(upTo: isInsideCharacter ? runEnd + 1 : runEnd, paragraphStyle: paragraphStyle, style: style)
        }
        if position < units.count {
            if reader.isDamaged { findings.add(.simplified, "the note's styles are damaged: the rest of its text was written plain") }
            add(upTo: units.count, paragraphStyle: ParagraphStyle(), style: CharacterStyle())
        }
        if hasStyle { paragraphs.append(paragraph) }
    }

    // MARK: Styles

    private static func styles(of run: ProtobufMessage, findings: inout ReaderFindings) -> (ParagraphStyle, CharacterStyle) {
        var paragraph = ParagraphStyle()
        var style = CharacterStyle()
        var reader = run.fields
        while let field = reader.next() {
            switch field.number {
            case 2: if let message = field.message { paragraph = paragraphStyle(message) }
            case 5:
                style.isBold = field.integer & 1 != 0
                style.isItalic = field.integer & 2 != 0
            case 6: style.isUnderlined = field.integer != 0
            case 7: style.isStruckOut = field.integer != 0
            case 8: style.baseline = field.integer.signum()
            case 9: style.link = field.text.flatMap { $0.isEmpty ? nil : $0 }
            case 10: style.color = field.message.flatMap(color)
            case 12:
                guard let message = field.message else { break }
                style.attachment = Attachment(identifier: message.last(1)?.text?.uppercased() ?? "", type: message.last(2)?.text?.lowercased() ?? "")
            case 14: style.highlight = field.integer
            case 1: break
            case 3: findings.add(.simplified, "text in a font or size of its own was written without it")
            // Fields that notes have and no description explains with certainty. Said once, as every note may have them.
            case 4, 11, 13, 15, 16: findings.addOnce("text carries details no description of Notes explains (number \(field.number)): they were left out")
            default: findings.add(.simplified, "a style of text that this importer does not know (number \(field.number)) was left out")
            }
        }
        return (paragraph, style)
    }

    private static func paragraphStyle(_ message: ProtobufMessage) -> ParagraphStyle {
        var style = ParagraphStyle()
        var number = -1
        var isDone = false
        var reader = message.fields
        while let field = reader.next() {
            switch field.number {
            case 1: number = field.integer
            // 0 is left, 1 to 3 center, right and justified. Text aligned as its language is written has another number.
            case 2: style.isAligned = (1...3).contains(field.integer)
            // No list or quote on a screen is this deep: a larger number is a damaged one.
            case 4: style.indent = max(0, min(field.integer, 24))
            case 5: isDone = field.message?.last(2)?.integer ?? 0 != 0
            case 7: style.firstNumber = (1...999_999).contains(field.integer) ? field.integer : 0
            case 8: style.quoteLevel = max(0, min(field.integer, 8))
            default: break
            }
        }
        switch number {
        case 0: style.kind = .title
        case 1: style.kind = .heading
        case 2: style.kind = .subheading
        case -1, 3: style.kind = .body
        case 4: style.kind = .monospaced
        case 100, 101: style.kind = .bulleted
        case 102: style.kind = .numbered
        case 103: style.kind = .check(isDone: isDone)
        default: style.kind = .unknown(number)
        }
        return style
    }

    /// A color of four fractions, red, green, blue and how opaque it is, as the other importers write a text's color.
    private static func color(_ message: ProtobufMessage) -> String? {
        let parts = (1...3).map { number -> Int in
            guard let part = message.last(number)?.float, part.isFinite else { return 0 }
            return Int((max(0, min(part, 1)) * 255).rounded())
        }
        return CSSColor(red: parts[0], green: parts[1], blue: parts[2]).textColor
    }
}
