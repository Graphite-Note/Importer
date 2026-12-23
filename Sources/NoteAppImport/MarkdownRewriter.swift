/**
 * File: MarkdownRewriter.swift
 * ----------------------------
 * Layer: Note apps
 * Description: Goes through a note that is Markdown already and hands its links, wiki links and an app's own syntax to
 *              the importer of that app, leaving code, escaped characters and everything else as written, in time that
 *              grows with the length of the text alone.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import ImporterCore

/// One line of Markdown as its characters, with the bracket that closes each opening one.
struct MarkdownLine {
    let characters: [Character]
    /// The index of the bracket closing the one at each index, `-1` where there is none.
    private(set) var closings: [Int]
    /// The index after the code span starting at each index, `-1` where none starts.
    private(set) var codeEnds: [Int]

    init(_ text: some StringProtocol) {
        characters = Array(text)
        closings = [Int](repeating: -1, count: characters.count)
        codeEnds = [Int](repeating: -1, count: characters.count)
        findCodeSpans()
        findClosings()
    }

    private mutating func findCodeSpans() {
        var runs: [(start: Int, length: Int)] = []
        var index = 0
        while index < characters.count {
            if characters[index] == "`" {
                let start = index
                while index < characters.count, characters[index] == "`" { index += 1 }
                runs.append((start, index - start))
            } else {
                index += characters[index] == "\\" ? 2 : 1
            }
        }
        // The next run of the same length after each run, found from the end.
        var nextOfLength: [Int: Int] = [:]
        var closing = [Int](repeating: -1, count: runs.count)
        for position in stride(from: runs.count - 1, through: 0, by: -1) {
            closing[position] = nextOfLength[runs[position].length] ?? -1
            nextOfLength[runs[position].length] = position
        }
        var position = 0
        while position < runs.count {
            guard closing[position] >= 0 else {
                position += 1
                continue
            }
            let end = runs[closing[position]]
            codeEnds[runs[position].start] = end.start + end.length
            position = closing[position] + 1
        }
    }

    private mutating func findClosings() {
        var square: [Int] = [], round: [Int] = [], curly: [Int] = []
        var index = 0
        while index < characters.count {
            if codeEnds[index] >= 0 {
                index = codeEnds[index]
                continue
            }
            switch characters[index] {
            case "\\": index += 1
            case "[": square.append(index)
            case "(": round.append(index)
            case "{": curly.append(index)
            case "]": if let open = square.popLast() { closings[open] = index }
            case ")": if let open = round.popLast() { closings[open] = index }
            case "}": if let open = curly.popLast() { closings[open] = index }
            default: break
            }
            index += 1
        }
    }

    /// The text of `range`.
    func text(_ range: Range<Int>) -> String {
        String(characters[range])
    }

    /// Whether `text` starts at `position`.
    func starts(with text: String, at position: Int) -> Bool {
        var index = position
        for character in text {
            guard index < characters.count, characters[index] == character else { return false }
            index += 1
        }
        return true
    }

    /// The range inside doubled brackets (`[[…]]`, `((…))`, `{{…}}`) that open at `position`, `nil` when they do not close
    /// together.
    func insideDoubled(at position: Int) -> Range<Int>? {
        guard position + 1 < characters.count, characters[position] == characters[position + 1], closings[position] > 0,
            closings[position] == closings[position + 1] + 1, closings[position + 1] >= position + 2
        else { return nil }
        return (position + 2)..<closings[position + 1]
    }

    /// The index where `text` is found next at or after `position`.
    func next(_ text: String, from position: Int) -> Int? {
        guard let first = text.first else { return nil }
        var index = position
        while index < characters.count {
            if characters[index] == first, starts(with: text, at: index) { return index }
            index += 1
        }
        return nil
    }
}

/// A Markdown link or picture found in a line.
struct MarkdownLinkFound {
    var isPicture: Bool
    /// Where the text between the square brackets is in the line. It is read when a dialect needs it: brackets nested
    /// thousands deep would otherwise be copied once for each of them.
    var labelRange: Range<Int>
    /// The destination, without the `<` and `>` around it or the title after it.
    var destination: String
    /// The index the link starts at, that of its `!` for a picture.
    var start: Int
    /// The index after the link's closing parenthesis.
    var end: Int
}

/// What an app's Markdown has of its own. Each function gives the text to write and the index after what it replaces, or
/// `nil` to leave the text as it is.
protocol MarkdownDialect {
    mutating func link(_ link: MarkdownLinkFound, in line: MarkdownLine) -> (text: String, end: Int)?
    mutating func wikiLink(_ inside: String, isEmbed: Bool, end: Int, in line: MarkdownLine) -> (text: String, end: Int)?
    /// The app's syntax that starts at `position`, where no code, link or escape does.
    mutating func syntax(at position: Int, in line: MarkdownLine) -> (text: String, end: Int)?
}

enum MarkdownRewriter {
    /// `text` with each line outside code blocks rewritten by `dialect`.
    static func rewrite(_ text: String, with dialect: inout some MarkdownDialect) -> String {
        var result: [String] = []
        var fence: (character: Character, length: Int)?
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if let open = fence {
                if let found = fenceRun(in: line, allowsMarkers: false), found.character == open.character, found.length >= open.length,
                    found.rest.trimmingSpaces().isEmpty
                {
                    fence = nil
                }
                result.append(String(line))
            } else if let found = fenceRun(in: line, allowsMarkers: true), found.character == "~" || !found.rest.contains("`") {
                fence = (found.character, found.length)
                result.append(String(line))
            } else {
                result.append(rewriteLine(line, with: &dialect))
            }
        }
        return result.joined(separator: "\n")
    }

    /// The run of three or more backticks or tildes a line starts with, after its indent and, with `allowsMarkers`, the
    /// marks of the lists and quotes it is in.
    static func fenceRun(in line: some StringProtocol, allowsMarkers: Bool) -> (character: Character, length: Int, rest: String)? {
        let characters = Array(line)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == " " || character == "\t" || character == ">" {
                index += 1
            } else if allowsMarkers, "-*+".contains(character), index + 1 < characters.count, characters[index + 1] == " " {
                index += 2
            } else {
                break
            }
        }
        guard index < characters.count, characters[index] == "`" || characters[index] == "~" else { return nil }
        let start = index
        while index < characters.count, characters[index] == characters[start] { index += 1 }
        return index - start >= 3 ? (characters[start], index - start, String(characters[index...])) : nil
    }

    /// One line rewritten by `dialect`.
    static func rewriteLine(_ text: some StringProtocol, with dialect: inout some MarkdownDialect) -> String {
        let line = MarkdownLine(text)
        let characters = line.characters
        var result = ""
        var index = 0
        // The destinations of links kept as written: from each link's `]` to its end, nothing is read as syntax.
        var keptUntil: [Int: Int] = [:]
        while index < characters.count {
            let character = characters[index]
            if let end = keptUntil[index] {
                result += line.text(index..<end)
                index = end
                continue
            }
            if line.codeEnds[index] >= 0 {
                result += line.text(index..<line.codeEnds[index])
                index = line.codeEnds[index]
                continue
            }
            if character == "\\", index + 1 < characters.count {
                result += line.text(index..<(index + 2))
                index += 2
                continue
            }
            let bracket = character == "!" && index + 1 < characters.count && characters[index + 1] == "[" ? index + 1 : index
            if characters[bracket] == "[" {
                if let inside = line.insideDoubled(at: bracket) {
                    let end = inside.upperBound + 2
                    if let replaced = dialect.wikiLink(line.text(inside), isEmbed: bracket > index, end: end, in: line) {
                        result += replaced.text
                        index = max(replaced.end, index + 1)
                    } else {
                        result += line.text(index..<end)
                        index = end
                    }
                    continue
                }
                if let link = link(at: bracket, isPicture: bracket > index, in: line) {
                    if let replaced = dialect.link(link, in: line) {
                        result += replaced.text
                        index = max(replaced.end, index + 1)
                        continue
                    }
                    keptUntil[line.closings[bracket]] = link.end
                    result += line.text(index..<(bracket + 1))
                    index = bracket + 1
                    continue
                }
            }
            if let replaced = dialect.syntax(at: index, in: line) {
                result += replaced.text
                index = max(replaced.end, index + 1)
                continue
            }
            result.append(character)
            index += 1
        }
        return result
    }

    /// The link whose label opens at `bracket`: `[label](destination "title")`.
    static func link(at bracket: Int, isPicture: Bool, in line: MarkdownLine) -> MarkdownLinkFound? {
        let labelEnd = line.closings[bracket]
        guard labelEnd > bracket, labelEnd + 1 < line.characters.count, line.characters[labelEnd + 1] == "(" else { return nil }
        let open = labelEnd + 1
        guard line.closings[open] > open else { return nil }
        let inside = line.text((open + 1)..<line.closings[open]).trimmingSpaces()
        var destination = inside
        if inside.hasPrefix("<"), let close = inside.firstIndex(of: ">") {
            destination = String(inside[inside.index(after: inside.startIndex)..<close])
        } else if let title = inside.range(ofText: " \"") ?? inside.range(ofText: " '") {
            destination = String(inside[..<title.lowerBound]).trimmingSpaces()
        }
        return MarkdownLinkFound(isPicture: isPicture, labelRange: (bracket + 1)..<labelEnd, destination: destination,
                                 start: isPicture ? bracket - 1 : bracket, end: line.closings[open] + 1)
    }

    /// The text of a wiki link: its target, and the label shown where it is not the target. The characters that would end
    /// the link are left out of the label.
    static func wikiLink(_ target: String, label: String? = nil, isEmbed: Bool = false) -> String {
        let shown = label.map { $0.replacingEvery("[", with: "").replacingEvery("]", with: "").replacingEvery("|", with: " ")
            .replacingEvery("\n", with: " ").trimmingSpaces() } ?? ""
        return (isEmbed ? "![[" : "[[") + target + (shown.isEmpty || shown == target ? "" : "|" + shown) + "]]"
    }
}

/// A Markdown note's own properties, kept as they are written.
enum NoteHeader {
    /// The lines of the properties `text` starts with, between its `---` lines, and the text after them. `nil` lines for a
    /// text without properties.
    static func split(_ text: String) -> (lines: [String]?, body: String) {
        guard text.hasPrefix("---\n") else { return (nil, text) }
        var lines: [String] = []
        var index = text.index(text.startIndex, offsetBy: 4)
        while index < text.endIndex {
            let end = text[index...].firstIndex(of: "\n") ?? text.endIndex
            let line = text[index..<end]
            let next = end < text.endIndex ? text.index(after: end) : end
            if line.trimmingSpaces() == "---" || line.trimmingSpaces() == "..." { return (lines, String(text[next...])) }
            lines.append(String(line))
            index = next
        }
        return (nil, text)
    }

    /// The names of the properties `lines` give.
    static func names(in lines: [String]) -> Set<String> {
        var names: Set<String> = []
        for line in lines {
            guard let first = line.first, !first.isWhitespace, first != "#", first != "-", let colon = line.firstIndex(of: ":") else { continue }
            names.insert(line[..<colon].trimmingSpaces().trimming(anyOf: "\"'").lowercased())
        }
        return names
    }

    /// `frontMatter` without the properties `lines` give already.
    static func leavingOut(_ lines: [String], from frontMatter: FrontMatter) -> FrontMatter {
        let known = names(in: lines)
        return FrontMatter(properties: frontMatter.properties.filter { !known.contains($0.name.lowercased()) })
    }

    /// The properties `lines` as written, with those of `frontMatter` after them.
    static func merged(_ lines: [String], with frontMatter: FrontMatter) -> String {
        let added = frontMatter.isEmpty ? "" : String(frontMatter.yaml.dropFirst(4).dropLast(4))
        return "---\n" + lines.map { $0 + "\n" }.joined() + added + "---\n"
    }
}
