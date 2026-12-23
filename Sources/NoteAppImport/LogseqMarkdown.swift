/**
 * File: LogseqMarkdown.swift
 * --------------------------
 * Layer: Note apps
 * Description: Logseq's own Markdown as Obsidian and Graphite read it: page links and tags, block references, embeds and
 *              macros, pictures with their sizes, task markers, priorities, scheduled and due days, and the blocks
 *              between #+BEGIN and #+END.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import ImporterCore

/// What Logseq's Markdown has of its own.
struct LogseqMarkdown: MarkdownDialect {
    let references: OutlineReferences
    /// The link target of each file of the graph's `assets`, by its path in lowercase.
    let files: [String: String]
    /// The folder of the page, which the addresses in it start from.
    let folder: [String]
    private(set) var findings = ReaderFindings()
    private var clozeDepth = 0

    init(references: OutlineReferences, files: [String: String], folder: [String]) {
        self.references = references
        self.files = files
        self.folder = folder
    }

    mutating func add(_ severity: ImportReport.Severity, _ message: String) {
        findings.add(severity, message)
    }

    private mutating func noteMissingBlock() {
        findings.add(.leftOut, "a reference to a block the graph does not hold was kept as written")
    }

    // MARK: Inline

    mutating func link(_ link: MarkdownLinkFound, in line: MarkdownLine) -> (text: String, end: Int)? {
        let destination = link.destination
        if destination.hasPrefix("[["), destination.hasSuffix("]]"), destination.count > 4 {
            return (references.pageLink(to: String(destination.dropFirst(2).dropLast(2)), label: line.text(link.labelRange)), link.end)
        }
        if destination.hasPrefix("(("), destination.hasSuffix("))"), destination.count > 4 {
            if let written = references.blockLink(to: String(destination.dropFirst(2).dropLast(2)), label: line.text(link.labelRange)) { return (written, link.end) }
            noteMissingBlock()
            return nil
        }
        // The size Logseq writes after a picture, `{:height 300, :width 200}`.
        var end = link.end
        var width: String?
        if line.starts(with: "{:", at: end), line.closings[end] > end {
            let words = line.text((end + 1)..<line.closings[end]).split(whereSeparator: { $0 == " " || $0 == "," })
            if let index = words.firstIndex(of: ":width"), index + 1 < words.count, let points = Int(words[index + 1]), (1...10_000).contains(points) {
                width = String(points)
            }
            end = line.closings[end] + 1
        }
        guard let path = ExportPaths.resolved(destination, from: folder), path.contains("assets") || files[ExportPaths.key(path)] != nil else {
            return end == link.end ? nil : (line.text(link.start..<link.end), end)
        }
        guard let target = files[ExportPaths.key(path)] else {
            findings.add(.leftOut, "a picture or file the graph does not hold was marked in its place (\(path.last ?? destination))")
            return ("_(not in the export: \(path.last ?? destination))_", end)
        }
        return (MarkdownRewriter.wikiLink(target, label: link.isPicture ? width : line.text(link.labelRange), isEmbed: link.isPicture), end)
    }

    mutating func wikiLink(_ inside: String, isEmbed: Bool, end: Int, in line: MarkdownLine) -> (text: String, end: Int)? {
        inside.trimmingSpaces().isEmpty ? nil : (references.pageLink(to: inside, isEmbed: isEmbed), end)
    }

    mutating func syntax(at position: Int, in line: MarkdownLine) -> (text: String, end: Int)? {
        switch line.characters[position] {
        case "(":
            guard let inside = line.insideDoubled(at: position), inside.count == 36 else { return nil }
            let identifier = line.text(inside)
            guard LogseqMarkdown.isIdentifier(identifier) else { return nil }
            let end = inside.upperBound + 2
            if let written = references.blockLink(to: identifier.lowercased(), isEmbed: position == 0 && end == line.characters.count) { return (written, end) }
            noteMissingBlock()
            return (line.text(position..<end), end)
        case "{":
            guard let inside = line.insideDoubled(at: position) else { return nil }
            return (macro(line.text(inside)), inside.upperBound + 2)
        case "#" where line.starts(with: "#[[", at: position):
            guard let inside = line.insideDoubled(at: position + 1) else { return nil }
            let title = line.text(inside)
            if references.page(titled: title) != nil { return (references.pageLink(to: title), inside.upperBound + 2) }
            return (TagName.cleaned(title).map { "#" + $0 } ?? references.pageLink(to: title), inside.upperBound + 2)
        case "^" where line.starts(with: "^^", at: position):
            guard let end = line.next("^^", from: position + 2), end > position + 2 else { return nil }
            return ("==" + MarkdownRewriter.rewriteLine(line.text((position + 2)..<end), with: &self) + "==", end + 2)
        default:
            return nil
        }
    }

    /// Whether `text` has the form of Logseq's identifiers: a UUID.
    static func isIdentifier(_ text: String) -> Bool {
        text.count == 36 && text.allSatisfy { $0.isHexDigit || $0 == "-" }
    }

    /// A macro, `{{name value}}`, as what comes nearest to it.
    private mutating func macro(_ inside: String) -> String {
        let trimmed = inside.trimmingSpaces()
        let name = trimmed.prefix(while: { !$0.isWhitespace }).lowercased()
        let value = trimmed.dropFirst(name.count).trimmingSpaces()
        switch name {
        case "embed":
            if value.hasPrefix("[["), value.hasSuffix("]]") { return references.pageLink(to: String(value.dropFirst(2).dropLast(2)), isEmbed: true) }
            if value.hasPrefix("(("), value.hasSuffix("))") {
                if let written = references.blockLink(to: value.dropFirst(2).dropLast(2).lowercased(), isEmbed: true) { return written }
                noteMissingBlock()
            }
        case "video", "youtube", "bilibili", "vimeo", "tweet", "twitter":
            if WebAddress(value) != nil {
                let isShown = value.contains(text: "youtube.com/") || value.contains(text: "youtu.be/") || name == "tweet" || name == "twitter"
                return isShown ? "![](\(value))" : "[\(value)](\(value))"
            }
        case "cloze":
            // A cloze inside clozes is read a few levels deep, as each one reads its own text again.
            if !value.isEmpty, clozeDepth < 4 {
                clozeDepth += 1
                defer { clozeDepth -= 1 }
                return "==" + MarkdownRewriter.rewriteLine(value, with: &self) + "=="
            }
        default: break
        }
        findings.add(.simplified, "Logseq's macros (queries, renderers and others) have no counterpart in a vault and were kept as code")
        return RoamMarkdown.code("{{" + inside + "}}")
    }

    // MARK: Blocks

    private static let markers: [(name: String, isDone: Bool, isShown: Bool)] = [
        ("TODO", false, false), ("LATER", false, false), ("DOING", false, true), ("NOW", false, true), ("IN-PROGRESS", false, true),
        ("WAITING", false, true), ("WAIT", false, true), ("DONE", true, false), ("CANCELED", true, true), ("CANCELLED", true, true),
    ]

    /// A block's first line without its task marker.
    static func withoutMarker(_ line: String) -> String {
        for marker in markers where line.hasPrefix(marker.name + " ") { return String(line.dropFirst(marker.name.count + 1)) }
        return line
    }

    /// The Markdown of a block's own lines, and its check box when it is a task.
    mutating func block(_ block: LogseqBlock) -> (text: String, checkbox: Bool?) {
        var lines = LogseqMarkdown.withoutLogbook(block.lines, note: &self)
        var checkbox: Bool?
        var ending = ""
        var struck = false
        if let first = lines.first {
            var text = first
            var heading = ""
            if OutlineWriter.isHeading(text) {
                heading = String(text.prefix(while: { $0 == "#" })) + " "
                text = String(text.dropFirst(heading.count))
            }
            for marker in LogseqMarkdown.markers where text == marker.name || text.hasPrefix(marker.name + " ") {
                text = String(text.dropFirst(marker.name.count + 1))
                checkbox = marker.isDone
                heading = ""
                if marker.name.hasPrefix("CANCEL") {
                    struck = true
                    findings.add(.simplified, "tasks canceled in Logseq are checked and struck through")
                } else if marker.isShown {
                    text = "**" + marker.name + "** " + text
                    findings.add(.simplified, "tasks marked \(marker.name) are open tasks with that word before their text")
                }
                break
            }
            for (letter, sign) in [("A", "⏫"), ("B", "🔼"), ("C", "🔽")] {
                if let found = text.range(ofText: "[#\(letter)]"), text[..<found.lowerBound].allSatisfy({ $0.isUppercase || " *-".contains($0) }) {
                    text = String(text[..<found.lowerBound]) + String(text[found.upperBound...].drop(while: { $0 == " " }))
                    ending += " " + sign
                    break
                }
            }
            if heading.isEmpty, checkbox == nil, let level = block.property("heading") {
                if let depth = Int(level), (1...6).contains(depth) { heading = String(repeating: "#", count: depth) + " " }
                if level == "true" { heading = "## " }
            }
            lines[0] = heading + text
        }
        var scheduled = "", due = "", repeated = ""
        lines = lines.filter { line in
            let trimmed = line.trimmingSpaces()
            for (name, sign) in [("SCHEDULED:", "⏳"), ("DEADLINE:", "📅")] where trimmed.hasPrefix(name) {
                guard let stamp = LogseqMarkdown.stamp(String(trimmed.dropFirst(name.count))) else { continue }
                if sign == "⏳" { scheduled = " ⏳ " + stamp.day } else { due = " 📅 " + stamp.day }
                if let rule = stamp.rule { repeated = " 🔁 " + rule }
                if stamp.losesSomething { findings.add(.simplified, "the time of day and the hourly repeat of a scheduled or due task were left out") }
                return false
            }
            return true
        }
        ending += repeated + scheduled + due
        while let last = lines.last, last.trimmingSpaces().isEmpty { lines.removeLast() }
        var written = MarkdownRewriter.rewrite(LogseqMarkdown.organized(lines, note: &self).joined(separator: "\n"), with: &self)
        if struck, !written.isEmpty {
            let end = written.firstIndex(of: "\n") ?? written.endIndex
            written = "~~\(written[..<end])~~\(written[end...])"
        }
        if !ending.isEmpty {
            let end = written.firstIndex(of: "\n") ?? written.endIndex
            written = "\(written[..<end])\(ending)\(written[end...])"
        }
        return (written, checkbox)
    }

    /// `lines` without Logseq's clock entries between `:LOGBOOK:` and `:END:`.
    private static func withoutLogbook(_ lines: [String], note: inout LogseqMarkdown) -> [String] {
        guard let start = lines.firstIndex(where: { $0.trimmingSpaces() == ":LOGBOOK:" }) else { return lines }
        note.findings.add(.leftOut, "the times Logseq clocked on tasks were left out")
        guard let end = lines[start...].firstIndex(where: { $0.trimmingSpaces() == ":END:" }) else { return Array(lines[..<start]) }
        return Array(lines[..<start]) + withoutLogbook(Array(lines[(end + 1)...]), note: &note)
    }

    /// The day of an org time stamp, `<2023-01-05 Thu 10:00 .+1w>`, and its repeat as the Tasks plugin writes one.
    static func stamp(_ text: String) -> (day: String, rule: String?, losesSomething: Bool)? {
        let words = text.trimming(anyOf: "<> ").split(separator: " ")
        guard let first = words.first, let day = CivilDateTime.reading(iso8601: String(first))?.dateTime.dateText else { return nil }
        var rule: String?
        var losesSomething = false
        for word in words.dropFirst() {
            if word.contains(":") { losesSomething = true }
            guard word.contains("+"), let unit = word.last, let count = Int(word.drop(while: { ".+".contains($0) }).dropLast()), count > 0 else { continue }
            guard let name = ["d": "day", "w": "week", "m": "month", "y": "year"][unit] else {
                losesSomething = true
                continue
            }
            rule = "every " + (count == 1 ? name : "\(count) \(name)s") + (word.hasPrefix(".+") ? " when done" : "")
        }
        return (day, rule, losesSomething)
    }

    /// `lines` with the blocks between `#+BEGIN_…` and `#+END_…` as quotes, callouts and code.
    private static func organized(_ lines: [String], note: inout LogseqMarkdown) -> [String] {
        var result: [String] = []
        var index = 0
        while index < lines.count {
            let trimmed = lines[index].trimmingSpaces()
            guard trimmed.uppercased().hasPrefix("#+BEGIN_") else {
                result.append(lines[index])
                index += 1
                continue
            }
            let name = trimmed.dropFirst(8).prefix(while: { !$0.isWhitespace }).uppercased()
            let argument = trimmed.dropFirst(8 + name.count).trimmingSpaces()
            let end = lines[(index + 1)...].firstIndex(where: { $0.trimmingSpaces().uppercased() == "#+END_" + name }) ?? lines.count
            let inside = Array(lines[(index + 1)..<end])
            if result.last.map({ !$0.isEmpty }) == true { result.append("") }
            switch name {
            case "SRC", "EXAMPLE", "EXPORT", "QUERY":
                let longest = inside.contains { $0.contains(text: "```") } ? "````" : "```"
                result += [longest + (name == "QUERY" ? "clojure" : name == "SRC" ? argument : "")] + inside + [longest]
                if name == "QUERY" { note.findings.add(.simplified, "Logseq's advanced queries have no counterpart in a vault and were kept as code") }
            case "NOTE", "TIP", "IMPORTANT", "CAUTION", "WARNING", "PINNED":
                result += ["> [!" + (name == "PINNED" ? "note] Pinned" : name.lowercased() + "]")] + inside.map { "> " + $0 }
            case "QUOTE":
                result += inside.map { "> " + $0 }
            case "COMMENT":
                result += ["%%"] + inside + ["%%"]
            default:
                result += inside
            }
            index = end + 1
            if index < lines.count { result.append("") }
        }
        return result
    }
}
