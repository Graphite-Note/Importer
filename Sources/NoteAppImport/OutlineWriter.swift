/**
 * File: OutlineWriter.swift
 * -------------------------
 * Layer: Note apps
 * Description: The outlines of Roam Research and Logseq as Markdown lists: each block an item, its lines and its blocks
 *              nested under it, headings at the top level as headings, and the identifiers other blocks link to.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import ImporterCore

/// One block of an outline, its text Markdown already.
struct OutlineItem {
    /// The block's text, its lines apart.
    var text: String
    /// Its check box: `nil` for none.
    var checkbox: Bool?
    /// The identifier links name it by, `nil` when none does.
    var identifier: String?
    /// Whether it is numbered among its neighbours.
    var isNumbered = false
    var children: [OutlineItem] = []

    /// Whether it holds nothing at all.
    var isEmpty: Bool {
        checkbox == nil && identifier == nil && children.isEmpty && text.trimmingSpacesAndLineBreaks().isEmpty
    }
}

enum OutlineWriter {
    /// The Markdown of a page's blocks. A block at the top level whose text is a heading is written as that heading, the
    /// blocks inside it as a list below it.
    static func markdown(for items: [OutlineItem]) -> String {
        var sections: [String] = []
        var run: [OutlineItem] = []
        func flush() {
            if !run.isEmpty { sections.append(list(run, indent: "").joined(separator: "\n")) }
            run = []
        }
        for item in items {
            if isHeading(item.text), item.checkbox == nil {
                flush()
                sections.append(item.text + (item.identifier.map { " ^" + $0 } ?? ""))
                run = item.children
            } else {
                run.append(item)
            }
        }
        flush()
        return sections.isEmpty ? "" : sections.joined(separator: "\n\n") + "\n"
    }

    /// Whether `text` is one line that Markdown reads as a heading.
    static func isHeading(_ text: String) -> Bool {
        let marks = text.prefix(while: { $0 == "#" })
        return (1...6).contains(marks.count) && text.dropFirst(marks.count).first == " " && !text.contains("\n")
    }

    private static func list(_ items: [OutlineItem], indent: String) -> [String] {
        var lines: [String] = []
        var number = 0
        // Empty blocks at the end are the line an outliner keeps ready for the next thought.
        var items = items[...]
        while let last = items.last, last.isEmpty { items.removeLast() }
        for item in items {
            number = item.isNumbered ? number + 1 : 0
            var marker = item.isNumbered ? "\(number)." : "-"
            // The item's own lines start where its text does, so that code in it keeps its indent.
            let own = indent + String(repeating: " ", count: marker.count + 1)
            if let isChecked = item.checkbox { marker += isChecked ? " [x]" : " [ ]" }
            let written = textLines(item)
            lines.append(indent + marker + " " + (written.first ?? "\u{00A0}"))
            for line in written.dropFirst() { lines.append(line.isEmpty ? "" : own + line) }
            lines.append(contentsOf: list(item.children, indent: indent + "    "))
        }
        return lines
    }

    /// The lines of an item's text, a line break kept between two lines of a paragraph, and its identifier at the end.
    private static func textLines(_ item: OutlineItem) -> [String] {
        var lines = item.text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while let last = lines.last, last.trimmingSpaces().isEmpty { lines.removeLast() }
        while let first = lines.first, first.trimmingSpaces().isEmpty { lines.removeFirst() }
        var isInFence = false
        var isLastLineCode = false
        for index in lines.indices {
            let isFence = MarkdownRewriter.fenceRun(in: lines[index], allowsMarkers: false) != nil
            isLastLineCode = isFence || isInFence
            if isFence { isInFence.toggle() }
            if !isInFence, !isFence, index + 1 < lines.count, !lines[index].isEmpty, !lines[index + 1].isEmpty,
                MarkdownRewriter.fenceRun(in: lines[index + 1], allowsMarkers: false) == nil, !isStructure(lines[index]), !isStructure(lines[index + 1])
            {
                lines[index] += "  "
            }
        }
        // A fence the block left open would take in the blocks after it.
        if isInFence { lines.append("```") }
        if let identifier = item.identifier {
            if lines.isEmpty {
                lines = ["^" + identifier]
            } else if isLastLineCode || isInFence || isStructure(lines[lines.count - 1]) {
                lines += ["", "^" + identifier]
            } else {
                lines[lines.count - 1] += " ^" + identifier
            }
        }
        return lines
    }

    /// Whether a line is a quote's or a table's, which no line break is written in.
    private static func isStructure(_ line: String) -> Bool {
        line.hasPrefix(">") || line.hasPrefix("|") || line.hasPrefix("$$")
    }
}

/// The value of a property written as `name:: value` in an outline.
enum OutlineProperty {
    /// The name and value of a line `name:: value`, `nil` for another line. A name holds no space in Logseq and may in
    /// Roam (`allowsSpaces`).
    static func read(_ line: some StringProtocol, allowsSpaces: Bool) -> (name: String, value: String)? {
        guard let separator = line.range(ofText: "::") else { return nil }
        let name = line[..<separator.lowerBound].trimmingSpaces()
        let rest = line[separator.upperBound...]
        guard !name.isEmpty, name.count <= 60, rest.isEmpty || rest.first == " ", !name.contains(where: { "`[](){}\"".contains($0) }),
            allowsSpaces || !name.contains(where: { $0.isWhitespace }), !name.contains(text: "http"), name.first.map({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" }) ?? false
        else { return nil }
        return (name, rest.trimmingSpaces())
    }

    /// `text` as a property's value: a number, a check box, a date, several links as a list, else text.
    static func value(_ text: String) -> PropertyValue {
        if text == "true" || text == "false" { return .checkbox(text == "true") }
        if let number = plainNumber(text) { return .number(number) }
        if let reading = CivilDateTime.reading(iso8601: text) {
            return .date(reading.hasTime ? reading.dateTime.dateTimeText : reading.dateTime.dateText)
        }
        let links = linkList(text)
        if links.count > 1 { return .list(links) }
        return .text(text)
    }

    /// The wiki links of a text that holds nothing else than links with commas and spaces between them, empty otherwise.
    static func linkList(_ text: String) -> [String] {
        let line = MarkdownLine(text)
        var links: [String] = []
        var index = 0
        while index < line.characters.count {
            if line.characters[index] == "," || line.characters[index].isWhitespace {
                index += 1
            } else if line.characters[index] == "[", let inside = line.insideDoubled(at: index) {
                links.append(line.text(index..<(inside.upperBound + 2)))
                index = inside.upperBound + 2
            } else {
                return []
            }
        }
        return links
    }

    /// `text` when it is a plain number as a property holds one, `nil` for one that would lose something as a number (the
    /// zeros a postal code starts with, a phone number's plus).
    static func plainNumber(_ text: String) -> String? {
        guard let first = text.first, first == "-" || first.isASCII && first.isNumber, let last = text.last, last.isASCII, last.isNumber,
            text.count <= 17, text.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber || $0 == "." }), text.filter({ $0 == "." }).count <= 1
        else { return nil }
        let digits = first == "-" ? text.dropFirst() : Substring(text)
        guard let lead = digits.first, lead.isNumber else { return nil }
        if lead == "0", digits.count > 1, digits.dropFirst().first != "." { return nil }
        return text
    }
}

/// The dates by which outliners name a day's page.
enum DailyNoteTitle {
    private static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october",
                                 "november", "december"]

    /// The day a page's title names (`January 5th, 2023` as Roam writes it, `Jan 5th, 2023` as Logseq does, `2023-01-05`,
    /// `2023_01_05`, `2023/01/05`), as `2023-01-05`. `nil` for another title.
    static func date(ofTitle title: String) -> String? {
        let trimmed = title.trimmingSpaces()
        for separator: Character in ["-", "_", "/"] {
            let parts = trimmed.split(separator: separator, omittingEmptySubsequences: false)
            if parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2, let year = Int(parts[0]), let month = Int(parts[1]),
                let day = Int(parts[2])
            {
                return CivilDateTime(year: year, month: month, day: day)?.dateText
            }
        }
        let words = trimmed.split(separator: " ", omittingEmptySubsequences: true)
        guard words.count == 3, words[1].hasSuffix(","), words[2].count == 4, let year = Int(words[2]) else { return nil }
        let name = words[0].lowercased()
        guard name.count >= 3, let month = months.firstIndex(where: { $0 == name || $0.prefix(3) == name }) else { return nil }
        let dayText = words[1].dropLast()
        let digits = dayText.prefix(while: { $0.isASCII && $0.isNumber })
        guard ["st", "nd", "rd", "th", ""].contains(String(dayText.dropFirst(digits.count))), let day = Int(digits) else { return nil }
        return CivilDateTime(year: year, month: month + 1, day: day)?.dateText
    }
}
