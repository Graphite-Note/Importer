/**
 * File: BearMarkdown.swift
 * ------------------------
 * Layer: Note apps
 * Description: Bear's own Markdown as Obsidian and Graphite read it: tags of several words, highlights, underlines,
 *              picture widths, and links to notes, headings and files.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import ImporterCore
import NotionImport

/// What Bear's Markdown has of its own.
///
/// Bear's tags end with a second `#` when they hold spaces (`#two words#`, documented by Bear). Its highlight was
/// `::text::` before Bear 2 and is `==text==` since, with a colored circle at its start for another color than yellow,
/// and its underline is `~text~` since Bear 2: these three are read as Bear's exports show them, the exact forms are not
/// documented. The italic, bold and underline marks of the first Bear (`/text/`, `*text*`, `_text_`) cannot be told
/// from Markdown and are left as they are.
struct BearMarkdown: MarkdownDialect {
    /// The link target of each note, by its title in lowercase.
    var notesByTitle: [String: String] = [:]
    /// The link target of each note, by Bear's identifier of it.
    var notesByIdentifier: [String: String] = [:]
    /// The link target of each file of the note, by its path in the bundle in lowercase (`assets/photo.png`).
    var files: [String: String] = [:]
    /// The files the note's text shows or links to.
    private(set) var shownFiles: Set<String> = []
    private(set) var findings = ReaderFindings()

    mutating func link(_ link: MarkdownLinkFound, in line: MarkdownLine) -> (text: String, end: Int)? {
        let destination = link.destination.percentDecoded ?? link.destination
        if destination.lowercased().hasPrefix("bear://") {
            guard let target = note(ofAddress: link.destination) else {
                findings.add(.leftOut, "a link to a note this import does not hold was kept, and opens Bear")
                return nil
            }
            return (MarkdownRewriter.wikiLink(target, label: line.text(link.labelRange)), link.end)
        }
        guard WebAddress(destination) == nil else { return nil }
        let settings = BearMarkdown.settings(after: link.end, in: line)
        let end = settings?.end ?? link.end
        let key = destination.lowercased()
        guard let target = files[key] else {
            guard key.hasPrefix("assets/") else { return nil }
            findings.add(.leftOut, "a picture or file the export does not hold was marked in its place (\(destination))")
            return ("_(not in the export: \(destination))_", end)
        }
        shownFiles.insert(key)
        if link.isPicture || settings?.isEmbedded == true {
            return (MarkdownRewriter.wikiLink(target, label: settings?.width.map(String.init), isEmbed: true), end)
        }
        return (MarkdownRewriter.wikiLink(target, label: line.text(link.labelRange)), end)
    }

    /// The note a `bear://x-callback-url/open-note?id=…` or `?title=…` address opens.
    private func note(ofAddress address: String) -> String? {
        guard let question = address.firstIndex(of: "?") else { return nil }
        for parameter in address[address.index(after: question)...].split(separator: "&") {
            guard let equals = parameter.firstIndex(of: "=") else { continue }
            let value = String(parameter[parameter.index(after: equals)...])
            let decoded = value.percentDecoded ?? value
            switch parameter[..<equals] {
            case "id": if let target = notesByIdentifier[decoded.lowercased()] { return target }
            case "title": if let target = notesByTitle[decoded.lowercased()] { return target }
            default: break
            }
        }
        return nil
    }

    /// The settings Bear writes after a picture or file, `<!-- {"width":300} -->`.
    private static func settings(after position: Int, in line: MarkdownLine) -> (width: Int?, isEmbedded: Bool, end: Int)? {
        guard line.starts(with: "<!--", at: position), let end = line.next("-->", from: position),
            let value = try? JSONValue.parse(line.text((position + 4)..<end)) // Any other comment stays as it is.
        else { return nil }
        let width = value["width"]?.integer ?? value["width"]?.string.flatMap { Int($0) }
        let embed = value["embed"]
        return (width.flatMap { (1...10_000).contains($0) ? $0 : nil }, embed?.bool == true || embed?.string == "true", end + 3)
    }

    mutating func wikiLink(_ inside: String, isEmbed: Bool, end: Int, in line: MarkdownLine) -> (text: String, end: Int)? {
        let parts = inside.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first else { return nil }
        let label = parts.count == 2 ? parts[1] : nil
        if let target = notesByTitle[first.lowercased()] { return (MarkdownRewriter.wikiLink(target, label: label ?? first, isEmbed: isEmbed), end) }
        // `[[Title/Heading]]` links to a heading; a title may hold slashes itself.
        var searchEnd = first.endIndex
        while let slash = first[..<searchEnd].lastIndex(of: "/") {
            if let target = notesByTitle[first[..<slash].lowercased()] {
                let heading = HTMLContentReader<NoReferences>.headingTarget(String(first[first.index(after: slash)...]))
                return (MarkdownRewriter.wikiLink(target + "#" + heading, label: label ?? first, isEmbed: isEmbed), end)
            }
            searchEnd = slash
        }
        return nil
    }

    mutating func syntax(at position: Int, in line: MarkdownLine) -> (text: String, end: Int)? {
        let characters = line.characters
        switch characters[position] {
        case "#":
            guard position == 0 || characters[position - 1].isWhitespace || "([,;".contains(characters[position - 1]) else { return nil }
            return BearMarkdown.tag(at: position, in: line)
        case ":" where line.starts(with: "::", at: position):
            return BearMarkdown.wrapped(in: "::", at: position, line: line).map { ("==" + $0.text + "==", $0.end) }
        case "=" where line.starts(with: "==", at: position):
            guard let found = BearMarkdown.wrapped(in: "==", at: position, line: line), let circle = found.text.first,
                let color = BearMarkdown.circles[circle], let background = NotionColors.backgroundColor(named: color)
            else { return nil }
            let text = found.text.dropFirst().trimmingSpaces()
            guard !text.isEmpty else { return nil }
            return (color == "yellow" ? "==" + text + "==" : "<mark style=\"background:\(background)\">\(text)</mark>", found.end)
        case "~" where !line.starts(with: "~~", at: position) && (position == 0 || characters[position - 1] != "~"):
            guard let found = BearMarkdown.wrapped(in: "~", at: position, line: line), !line.starts(with: "~", at: found.end) else { return nil }
            return ("<u>" + found.text + "</u>", found.end)
        case "~" where line.starts(with: "~~", at: position):
            return ("~~", position + 2)
        default:
            return nil
        }
    }

    private static let circles: [Character: String] = ["🔴": "red", "🟠": "orange", "🟡": "yellow", "🟢": "green", "🔵": "blue", "🟣": "purple", "🟤": "brown"]

    /// The text between `delimiter` at `position` and the next one, both right beside it.
    private static func wrapped(in delimiter: String, at position: Int, line: MarkdownLine) -> (text: String, end: Int)? {
        let start = position + delimiter.count
        guard start < line.characters.count, !line.characters[start].isWhitespace, let end = line.next(delimiter, from: start), end > start,
            !line.characters[end - 1].isWhitespace
        else { return nil }
        return (line.text(start..<end), end + delimiter.count)
    }

    /// A tag closed by a second `#`, as one of Obsidian's. `nil` for a tag of one word, which is one in both, and for a
    /// `#` that starts none.
    static func tag(at position: Int, in line: MarkdownLine) -> (text: String, end: Int)? {
        let characters = line.characters
        guard position + 1 < characters.count, !characters[position + 1].isWhitespace, characters[position + 1] != "#",
            let end = line.next("#", from: position + 1), !characters[end - 1].isWhitespace,
            end + 1 == characters.count || characters[end + 1].isWhitespace || ".,;:!?)]".contains(characters[end + 1]),
            let tag = TagName.cleaned(line.text((position + 1)..<end))
        else { return nil }
        return ("#" + tag, end + 1)
    }
}

/// Where nothing leads anywhere: for text without links.
struct NoReferences: HTMLReferenceResolving {
    func link(to address: String, label: String) -> ResolvedReference { WebReference.outside(address) }
    func media(at address: String) -> ResolvedReference { WebReference.outside(address) }
}
