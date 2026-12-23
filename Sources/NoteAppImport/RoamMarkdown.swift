/**
 * File: RoamMarkdown.swift
 * ------------------------
 * Layer: Note apps
 * Description: Roam Research's own Markdown as Obsidian and Graphite read it: page links and tags, block references and
 *              embeds, highlights, italics, formulas, and the components written between double braces.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import ImporterCore

/// What Roam Research's Markdown has of its own.
struct RoamMarkdown: MarkdownDialect {
    let references: OutlineReferences
    private(set) var findings = ReaderFindings()

    init(references: OutlineReferences) {
        self.references = references
    }

    mutating func link(_ link: MarkdownLinkFound, in line: MarkdownLine) -> (text: String, end: Int)? {
        let destination = link.destination
        if destination.hasPrefix("[["), destination.hasSuffix("]]"), destination.count > 4 {
            return (references.pageLink(to: String(destination.dropFirst(2).dropLast(2)), label: line.text(link.labelRange)), link.end)
        }
        if destination.hasPrefix("(("), destination.hasSuffix("))"), destination.count > 4 {
            let identifier = String(destination.dropFirst(2).dropLast(2))
            if let written = references.blockLink(to: identifier, label: line.text(link.labelRange)) { return (written, link.end) }
            noteMissingBlock()
            return nil
        }
        noteHosted(destination)
        return nil
    }

    mutating func add(_ severity: ImportReport.Severity, _ message: String) {
        findings.add(severity, message)
    }

    private mutating func noteHosted(_ address: String) {
        if address.contains(text: "firebasestorage.googleapis.com") {
            findings.add(.simplified, "a picture or file stays on Roam's servers, as the export holds its address alone, and shows only while it is there")
        }
    }

    private mutating func noteMissingBlock() {
        findings.add(.leftOut, "a reference to a block the export does not hold was kept as written")
    }

    mutating func wikiLink(_ inside: String, isEmbed: Bool, end: Int, in line: MarkdownLine) -> (text: String, end: Int)? {
        inside.trimmingSpaces().isEmpty ? nil : (references.pageLink(to: inside, isEmbed: isEmbed), end)
    }

    mutating func syntax(at position: Int, in line: MarkdownLine) -> (text: String, end: Int)? {
        switch line.characters[position] {
        case "(":
            guard let inside = line.insideDoubled(at: position), inside.count <= 40 else { return nil }
            let identifier = line.text(inside)
            guard RoamMarkdown.isIdentifier(identifier) else { return nil }
            let isWhole = position == 0 && inside.upperBound + 2 == line.characters.count
            if let written = references.blockLink(to: identifier, isEmbed: isWhole) { return (written, inside.upperBound + 2) }
            noteMissingBlock()
            return (line.text(position..<(inside.upperBound + 2)), inside.upperBound + 2)
        case "{":
            guard let inside = line.insideDoubled(at: position) else { return nil }
            return (component(line.text(inside)), inside.upperBound + 2)
        case "#" where line.starts(with: "#[[", at: position):
            guard let inside = line.insideDoubled(at: position + 1) else { return nil }
            let title = line.text(inside)
            if references.page(titled: title) != nil { return (references.pageLink(to: title), inside.upperBound + 2) }
            return (TagName.cleaned(title).map { "#" + $0 } ?? references.pageLink(to: title), inside.upperBound + 2)
        case "#" where position == 0 || line.characters[position - 1].isWhitespace:
            // A tag of one word may hold signs that end a tag in Obsidian (`#c++`).
            var end = position + 1
            while end < line.characters.count, !line.characters[end].isWhitespace, !",;:!?()[]{}\"'`".contains(line.characters[end]) { end += 1 }
            while end > position + 1, line.characters[end - 1] == "." { end -= 1 }
            let name = line.text((position + 1)..<end)
            guard !name.isEmpty, !name.contains("#"), let tag = TagName.cleaned(name) else { return nil }
            return ("#" + tag, end)
        case "^" where line.starts(with: "^^", at: position):
            return RoamMarkdown.wrapped("^^", at: position, in: line).map { ("==" + MarkdownRewriter.rewriteLine($0.text, with: &self) + "==", $0.end) }
        case "_" where line.starts(with: "__", at: position):
            return RoamMarkdown.wrapped("__", at: position, in: line).map { ("*" + MarkdownRewriter.rewriteLine($0.text, with: &self) + "*", $0.end) }
        case "$" where line.starts(with: "$$", at: position):
            guard let found = RoamMarkdown.wrapped("$$", at: position, in: line) else { return nil }
            let isWhole = position == 0 && found.end == line.characters.count
            return (isWhole ? "$$" + found.text + "$$" : "$" + found.text.trimmingSpaces() + "$", found.end)
        default:
            return nil
        }
    }

    private static func wrapped(_ mark: String, at position: Int, in line: MarkdownLine) -> (text: String, end: Int)? {
        let start = position + mark.count
        guard start < line.characters.count, let end = line.next(mark, from: start), end > start else { return nil }
        return (line.text(start..<end), end + mark.count)
    }

    /// Whether `text` has the form of Roam's identifiers: nine letters, digits, `-` and `_`, or a day's `01-05-2023`.
    static func isIdentifier(_ text: String) -> Bool {
        (6...40).contains(text.count) && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// A component, `{{[[name]]: value}}` or `{{name: value}}`, as what comes nearest to it.
    private mutating func component(_ inside: String) -> String {
        var name = inside.trimmingSpaces()
        var value = ""
        if name.hasPrefix("[["), let close = name.range(ofText: "]]") {
            value = String(name[close.upperBound...])
            name = String(name[name.index(name.startIndex, offsetBy: 2)..<close.lowerBound])
        } else if let colon = name.firstIndex(of: ":") {
            value = String(name[colon...])
            name = String(name[..<colon])
        }
        value = value.trimming(where: { $0 == ":" || $0.isSpaceOrTab })
        switch name.lowercased() {
        case "todo": return "☐"
        case "done": return "☑"
        case "embed", "embed-path", "embed-children":
            if value.hasPrefix("[["), value.hasSuffix("]]") { return references.pageLink(to: String(value.dropFirst(2).dropLast(2)), isEmbed: true) }
            if value.hasPrefix("(("), value.hasSuffix("))") {
                if let written = references.blockLink(to: String(value.dropFirst(2).dropLast(2)), isEmbed: true) { return written }
                noteMissingBlock()
            }
        case "video", "youtube", "audio", "pdf", "iframe":
            if WebAddress(value) != nil {
                noteHosted(value)
                let isYouTube = value.contains(text: "youtube.com/") || value.contains(text: "youtu.be/")
                return isYouTube ? "![](\(value))" : "[\(value)](\(value))"
            }
        default: break
        }
        findings.add(.simplified, "Roam's components (queries, buttons, diagrams and others) have no counterpart in a vault and were kept as code")
        return RoamMarkdown.code("{{" + inside + "}}")
    }

    /// `text` as inline code, between more backticks than it holds.
    static func code(_ text: String) -> String {
        guard text.contains("`") else { return "`" + text + "`" }
        var longest = 0, current = 0
        for character in text {
            current = character == "`" ? current + 1 : 0
            longest = max(longest, current)
        }
        let fence = String(repeating: "`", count: longest + 1)
        return fence + " " + text + " " + fence
    }
}
