/**
 * File: AppleNotesMarkdown.swift
 * ------------------------------
 * Layer: Note apps
 * Description: A text of Apple's Notes as the blocks the importers write: headings, lists by their indents, quotes and
 *              code, with its styles, links, tags, files and tables in their places.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore

/// What an attachment of a note is written as.
enum AppleNotesFragment {
    /// Content of a line.
    case inline([MarkdownInline])
    /// The files of an attachment, each embedded, with what is said below them.
    case files([MarkdownInline], [MarkdownBlock])
    /// A block that parts the text around it.
    case block(MarkdownBlock)
}

/// Where the notes that a note links to are.
struct AppleNotesLinks {
    /// The link target and the name of each imported note, by its identifier in capitals.
    var notes: [String: (target: String, name: String)] = [:]

    /// The link of `address`, shown as `label`.
    ///
    /// Notes has named a note by `applenotes:note/<identifier>` and, before, `applenotes://showNote?identifier=<identifier>`,
    /// with `notes` and `mobilenotes` in place of `applenotes` too.
    func link(to address: String, label: [MarkdownInline], findings: inout ReaderFindings) -> [MarkdownInline] {
        guard let identifier = AppleNotesLinks.noteIdentifier(in: address) else {
            if case .address(let outside) = WebReference.outside(address) { return [.link(destination: outside, label: label)] }
            findings.add(.simplified, "a link that leads nowhere outside the Mac was written as its text")
            return label
        }
        guard let note = notes[identifier.identifier] else {
            findings.add(.simplified, "a link to a note that was not imported still opens Apple's Notes")
            return [.link(destination: address, label: label)]
        }
        if identifier.namesPart { findings.add(.simplified, "a link to a part of a note leads to the note") }
        let shown = MarkdownInlineNormalizer.plainText(of: label).trimmingSpacesAndLineBreaks()
        let name = shown.isEmpty || shown == address ? note.name : shown
        return [.wikiLink(target: note.target, label: name == note.target ? nil : name, isEmbed: false)]
    }

    /// The identifier of the note `address` names, in capitals, and whether it names a part of it. `nil` for another address.
    static func noteIdentifier(in address: String) -> (identifier: String, namesPart: Bool)? {
        let lowered = address.lowercased()
        guard let scheme = ["applenotes:", "notes:", "mobilenotes:"].first(where: { lowered.hasPrefix($0) }) else { return nil }
        let rest = lowered.dropFirst(scheme.count)
        guard let start = rest.range(ofText: "identifier=")?.upperBound, rest.hasPrefix("//") else {
            guard let start = rest.range(ofText: "note/")?.upperBound else { return nil }
            let identifier = rest[start...].prefix(while: { $0 != "?" && $0 != "/" && $0 != "#" && $0 != "&" })
            let after = rest[start...].dropFirst(identifier.count)
            return identifier.isEmpty ? nil : (identifier.uppercased(), !after.isEmpty && !after.hasPrefix("?owneridentifier="))
        }
        let identifier = rest[start...].prefix(while: { $0 != "&" && $0 != "#" })
        return identifier.isEmpty ? nil : (identifier.uppercased(), false)
    }
}

/// Converts a note's paragraphs into blocks.
struct AppleNotesMarkdown {
    let links: AppleNotesLinks
    /// What each attachment is written as, by its identifier in capitals.
    let fragments: [String: AppleNotesFragment]
    private(set) var findings = ReaderFindings()
    /// The attachments the text has shown.
    private(set) var shownAttachments: Set<String> = []

    private typealias Paragraph = AppleNotesText.Paragraph

    init(links: AppleNotesLinks, fragments: [String: AppleNotesFragment]) {
        self.links = links
        self.fragments = fragments
    }

    /// The blocks of `paragraphs`.
    mutating func blocks(of paragraphs: [AppleNotesText.Paragraph]) -> [MarkdownBlock] {
        blocks(of: paragraphs[...], quoteLevel: 0)
    }

    /// The content of a table's cell on one line, its paragraphs parted by line breaks.
    mutating func cell(_ text: AppleNotesText) -> [MarkdownInline] {
        var inlines: [MarkdownInline] = []
        for (index, paragraph) in text.paragraphs.enumerated() {
            if index > 0 { inlines.append(.lineBreak) }
            for fragment in fragments(of: paragraph) {
                switch fragment {
                case .inline(let content), .files(let content, _): inlines += content
                case .block: findings.add(.leftOut, "a table inside a table's cell was left out")
                }
            }
        }
        while inlines.last == .lineBreak { inlines.removeLast() }
        return inlines
    }

    // MARK: Blocks

    /// The blocks of `paragraphs`, which are all inside `quoteLevel` quotes at least. It calls itself once for each quote
    /// inside a quote, which are eight at most.
    private mutating func blocks(of paragraphs: ArraySlice<Paragraph>, quoteLevel: Int) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        // The lines of body text gathered so far: Notes shows them right below each other.
        var lines: [MarkdownInline] = []
        func flush() {
            while lines.last == .lineBreak { lines.removeLast() }
            if !lines.isEmpty { blocks.append(.paragraph(lines)) }
            lines = []
        }
        var index = paragraphs.startIndex
        while index < paragraphs.endIndex {
            let paragraph = paragraphs[index]
            let kind = paragraph.style.kind
            if paragraph.style.quoteLevel > quoteLevel {
                let end = paragraphs[index...].firstIndex(where: { $0.style.quoteLevel <= quoteLevel }) ?? paragraphs.endIndex
                flush()
                blocks.append(.quote(self.blocks(of: paragraphs[index..<end], quoteLevel: quoteLevel + 1)))
                index = end
                continue
            }
            if paragraph.style.isAligned { findings.add(.simplified, "a paragraph that is centered, justified or set to the right is written to the left") }
            if kind.isListItem {
                let end = paragraphs[index...].firstIndex(where: { !$0.style.kind.isListItem || $0.style.quoteLevel != quoteLevel }) ?? paragraphs.endIndex
                flush()
                blocks += lists(of: paragraphs[index..<end])
                index = end
                continue
            }
            if kind == .monospaced {
                let end = paragraphs[index...].firstIndex(where: { $0.style.kind != .monospaced || $0.style.quoteLevel != quoteLevel }) ?? paragraphs.endIndex
                flush()
                blocks += code(of: paragraphs[index..<end])
                index = end
                continue
            }
            let content = fragments(of: paragraph)
            switch kind {
            case .title, .heading, .subheading:
                flush()
                var heading: [MarkdownInline] = []
                var after: [MarkdownBlock] = []
                for fragment in content {
                    switch fragment {
                    case .inline(let inlines): heading += inlines
                    case .files(let files, let below): after += [.paragraph(files)] + below
                    case .block(let block): after.append(block)
                    }
                }
                if !MarkdownInlineNormalizer.isBlank(heading) { blocks.append(.heading(level: kind == .title ? 1 : kind == .heading ? 2 : 3, heading)) }
                blocks += after
            default:
                if case .unknown(let number) = kind { findings.add(.simplified, "a paragraph of a kind this importer does not know (number \(number)) was written as plain text") }
                if paragraph.style.indent > 0 { findings.add(.simplified, "the indent of a paragraph outside a list was left out") }
                if !lines.isEmpty { lines.append(.lineBreak) }
                // Files alone on their line, and blocks, part the text.
                let hasText = content.contains { fragment in
                    if case .inline(let inlines) = fragment { return !MarkdownInlineNormalizer.isBlank(inlines) }
                    return false
                }
                for fragment in content {
                    switch fragment {
                    case .inline(let inlines): lines += inlines
                    case .files(let files, let below):
                        if hasText, below.isEmpty {
                            lines += files
                        } else {
                            flush()
                            blocks.append(.paragraph(files))
                            blocks += below
                        }
                    case .block(let block):
                        flush()
                        blocks.append(block)
                    }
                }
            }
            index += 1
        }
        flush()
        return blocks
    }

    /// The lists of `paragraphs`, all items. An item further in than the one before it belongs to that one. It calls itself
    /// once for each level, which are 25 at most.
    private mutating func lists(of paragraphs: ArraySlice<Paragraph>) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var items: [MarkdownListItem] = []
        var isNumbered = false
        var firstNumber = 1
        func flush() {
            if !items.isEmpty { blocks.append(isNumbered ? .numberedList(start: firstNumber, items) : .bulletList(items)) }
            items = []
        }
        var index = paragraphs.startIndex
        while index < paragraphs.endIndex {
            let paragraph = paragraphs[index]
            let end = paragraphs[(index + 1)...].firstIndex(where: { $0.style.indent <= paragraph.style.indent }) ?? paragraphs.endIndex
            if (paragraph.style.kind == .numbered) != isNumbered || paragraph.style.firstNumber > 0 && !items.isEmpty && isNumbered {
                flush()
                isNumbered = paragraph.style.kind == .numbered
            }
            if items.isEmpty { firstNumber = max(1, paragraph.style.firstNumber) }
            var item = MarkdownListItem(blocks: [])
            if case .check(let isDone) = paragraph.style.kind { item.checkbox = isDone }
            var line: [MarkdownInline] = []
            var after: [MarkdownBlock] = []
            for fragment in fragments(of: paragraph) {
                switch fragment {
                case .inline(let inlines): line += inlines
                case .files(let files, let below):
                    line += files
                    after += below
                case .block(let block): after.append(block)
                }
            }
            item.blocks = [.paragraph(line)] + after + lists(of: paragraphs[(index + 1)..<end])
            items.append(item)
            index = end
        }
        flush()
        return blocks
    }

    /// A block of code of `paragraphs`, parted where a file or a table stands in it.
    private mutating func code(of paragraphs: ArraySlice<Paragraph>) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var code: [String] = []
        func flush() {
            if code.contains(where: { !$0.isEmpty }) { blocks.append(.codeBlock(language: "", code: code.joined(separator: "\n"))) }
            code = []
        }
        for paragraph in paragraphs {
            if paragraph.pieces.contains(where: { piece in
                var style = piece.style
                style.attachment = nil
                return style != AppleNotesText.CharacterStyle()
            }) { findings.add(.simplified, "styles and links inside monospaced text were left out, as a block of code holds none") }
            guard paragraph.pieces.contains(where: { $0.style.attachment != nil }) else {
                code.append(paragraph.pieces.map { $0.text.replacingEvery("\u{2028}", with: "\n") }.joined())
                continue
            }
            var line = ""
            for fragment in fragments(of: paragraph) {
                switch fragment {
                case .inline(let inlines): line += MarkdownInlineNormalizer.plainText(of: inlines)
                case .files(let files, let below):
                    flush()
                    blocks += [.paragraph(files)] + below
                case .block(let block):
                    flush()
                    blocks.append(block)
                }
            }
            if !line.isEmpty { code.append(line) }
        }
        flush()
        return blocks
    }

    // MARK: A line

    /// The content of a paragraph: its text with its styles, pieces with one link together, and its attachments.
    private mutating func fragments(of paragraph: Paragraph) -> [AppleNotesFragment] {
        var result: [AppleNotesFragment] = []
        var inlines: [MarkdownInline] = []
        var linked: (address: String, label: [MarkdownInline])?
        func endLink() {
            if let link = linked { inlines += links.link(to: link.address, label: link.label, findings: &findings) }
            linked = nil
        }
        for (index, piece) in paragraph.pieces.enumerated() {
            if let attachment = piece.style.attachment {
                endLink()
                switch fragment(of: attachment) {
                case .inline(let content):
                    // A tag starts after a space and ends before one.
                    if case .markdown? = content.first, let last = MarkdownInlineNormalizer.plainText(of: Array(inlines.suffix(1))).last, !last.isWhitespace {
                        inlines.append(.text(" "))
                    }
                    inlines += content
                    if case .markdown? = content.last, index + 1 < paragraph.pieces.count, let next = paragraph.pieces[index + 1].text.first,
                        next == "\u{FFFC}" || TagName.isAllowed(next)
                    {
                        inlines.append(.text(" "))
                    }
                case let other:
                    if !inlines.isEmpty { result.append(.inline(inlines)) }
                    inlines = []
                    result.append(other)
                }
                continue
            }
            var text = piece.text
            if text.contains(text: "\u{FFFC}") {
                findings.add(.leftOut, "an attachment the note's text does not name was left out")
                text = text.replacingEvery("\u{FFFC}", with: "")
            }
            guard !text.isEmpty else { continue }
            if let address = piece.style.link {
                if linked?.address != address { endLink() }
                linked = (address, (linked?.label ?? []) + styled(lines(text, findsAddresses: false), piece.style))
            } else {
                endLink()
                inlines += styled(lines(text, findsAddresses: true), piece.style)
            }
        }
        endLink()
        if !inlines.isEmpty { result.append(.inline(inlines)) }
        return result
    }

    private mutating func fragment(of attachment: AppleNotesText.Attachment) -> AppleNotesFragment {
        guard let fragment = fragments[attachment.identifier] else {
            findings.add(.leftOut, "an attachment the database does not hold was marked in its place (\(attachment.type.isEmpty ? "of no type" : attachment.type))")
            return .inline([.emphasis([.text("(attachment not found)")])])
        }
        guard shownAttachments.insert(attachment.identifier).inserted, !attachment.type.hasPrefix(AppleNotesLibrary.inlineTypePrefix) else {
            // What stands inside a line may do so again. A table or a file written a second time would be a copy of it.
            if attachment.type.hasPrefix(AppleNotesLibrary.inlineTypePrefix) { return fragment }
            findings.add(.simplified, "an attachment the note names twice was written once")
            return .inline([])
        }
        return fragment
    }

    /// `text` with a line break where Notes breaks a line inside a paragraph.
    private func lines(_ text: String, findsAddresses: Bool) -> [MarkdownInline] {
        let whole = text.replacingEvery("\u{2028}", with: "\n")
        if findsAddresses { return PlainText.inlines(whole) }
        var inlines: [MarkdownInline] = []
        for (index, line) in whole.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if index > 0 { inlines.append(.lineBreak) }
            if !line.isEmpty { inlines.append(.text(String(line))) }
        }
        return inlines
    }

    /// The colors of Notes' highlights, by their numbers, as the backgrounds the importers write: Notes' mint is teal.
    private static let highlightColors = [1: "purple", 2: "pink", 3: "orange", 4: "teal", 5: "blue"]

    private mutating func styled(_ inlines: [MarkdownInline], _ style: AppleNotesText.CharacterStyle) -> [MarkdownInline] {
        var result = inlines
        if style.baseline != 0 {
            let element = style.baseline > 0 ? "sup" : "sub"
            result = [.markdown("<\(element)>")] + result + [.markdown("</\(element)>")]
        }
        if style.isStruckOut { result = [.strikethrough(result)] }
        if style.isUnderlined { result = [.underline(result)] }
        if style.isItalic { result = [.emphasis(result)] }
        if style.isBold { result = [.strong(result)] }
        if let color = style.color { result = [.textColor(color, result)] }
        if style.highlight != 0 {
            if AppleNotesMarkdown.highlightColors[style.highlight] == nil { findings.add(.simplified, "a highlight in a color this importer does not know was written as a plain one") }
            result = CSSColor.highlighted(result, colorName: AppleNotesMarkdown.highlightColors[style.highlight] ?? "yellow")
        }
        return result
    }
}
