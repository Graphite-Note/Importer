/**
 * File: OneNoteMarkdown.swift
 * ---------------------------
 * Layer: Note apps
 * Description: Writes a page of OneNote as Markdown: headings, lists with their numbers, check boxes, tables, pictures and
 *              files, and the styles and links inside a line.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore

/// Where the pages and files are that a page names.
struct OneNoteLinks {
    /// The link target and the name of each imported page, by the identifier OneNote's links name it with.
    var pages: [OneNoteGUID: (target: String, name: String)] = [:]
    /// The link target of each file of the section that is copied.
    var files: [OneNoteStoredFile: String] = [:]
    /// The tag each label of a note tag is written as.
    var tags: [String: String] = [:]
}

/// Converts what is on a page into blocks.
struct OneNoteMarkdown {
    let links: OneNoteLinks
    /// The day of a moment, in the person's time zone.
    let day: (_ secondsSince1970: Int64) -> String?
    private(set) var findings = ReaderFindings()

    init(links: OneNoteLinks, day: @escaping (_ secondsSince1970: Int64) -> String?) {
        self.links = links
        self.day = day
    }

    // The names of OneNote's paragraph styles. The published format names `p`, `PageTitle` and `PageDateTime` in its example
    // alone, and gives no list: the others are those OneNote's own menu of styles has in the pages it publishes as HTML.
    private static func headingLevel(_ styleName: String) -> Int? {
        switch styleName.lowercased() {
        case "h1", "pagetitle": return 1
        case "h2": return 2
        case "h3": return 3
        case "h4": return 4
        case "h5": return 5
        case "h6": return 6
        default: return nil
        }
    }

    private static let codeStyle = "code"
    private static let quoteStyle = "blockquote"

    /// Whether the style `name` has a block of its own in Markdown, which then says how the text looks.
    static func isNamed(_ name: String) -> Bool {
        headingLevel(name) != nil || name.lowercased() == codeStyle || name.lowercased() == quoteStyle
    }

    // MARK: Blocks

    /// The blocks of what is on a page.
    mutating func blocks(of items: [OneNotePage.Item]) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        for item in items {
            switch item {
            case .outline(let elements): blocks += self.blocks(of: elements)
            case .content(let content): blocks += self.blocks(of: [OneNoteElement(list: nil, content: content)])
            }
        }
        return blocks
    }

    /// The blocks of lines next to each other. It calls itself for the lines below a line, which the reader keeps to a depth.
    private mutating func blocks(of elements: [OneNoteElement]) -> [MarkdownBlock] {
        var gathered = GatheredBlocks()
        // The last number of each kind of list: a list goes on after other lines between its items (2.3.20).
        var numbers: [[UInt16]: Int] = [:]
        for element in elements {
            let box = tags(of: element.content).first { $0.isCheckable }
            if element.list != nil || box != nil {
                append(item(element, checkbox: box?.isDone), list: element.list, numbers: &numbers, to: &gathered)
                continue
            }
            gathered.endList()
            switch element.content {
            case .text(let paragraph)?: append(paragraph, to: &gathered)
            case let content?:
                gathered.endLines()
                gathered.blocks += self.blocks(of: content)
            case nil: break
            }
            guard !element.children.isEmpty else { continue }
            gathered.endLines()
            if element.children.contains(where: { $0.list == nil && !tags(of: $0.content).contains(where: { $0.isCheckable }) }), headingLevel(of: element) == nil {
                findings.add(.simplified, "the indent of lines outside a list was left out")
            }
            gathered.blocks += blocks(of: element.children)
        }
        gathered.endLines()
        gathered.endList()
        return gathered.blocks
    }

    /// The blocks made so far, and the lines and items not yet in one.
    private struct GatheredBlocks {
        var blocks: [MarkdownBlock] = []
        /// Lines of text OneNote shows right below each other.
        var lines: [MarkdownInline] = []
        var code: [String] = []
        var quote: [MarkdownInline] = []
        var items: [MarkdownListItem] = []
        var isNumbered = false
        /// How the numbers of the list are written.
        var pattern: [UInt16] = []
        var firstNumber = 1

        mutating func endLines() {
            if !lines.isEmpty { blocks.append(.paragraph(lines)) }
            if code.contains(where: { !$0.isEmpty }) { blocks.append(.codeBlock(language: "", code: code.joined(separator: "\n"))) }
            if !quote.isEmpty { blocks.append(.quote([.paragraph(quote)])) }
            (lines, code, quote) = ([], [], [])
        }

        mutating func endList() {
            if !items.isEmpty { blocks.append(isNumbered ? .numberedList(start: firstNumber, items) : .bulletList(items)) }
            items = []
        }
    }

    private func headingLevel(of element: OneNoteElement) -> Int? {
        if case .text(let paragraph)? = element.content { return OneNoteMarkdown.headingLevel(paragraph.styleName) }
        return nil
    }

    private func tags(of content: OneNoteContent?) -> [OneNoteTag] {
        switch content {
        case .text(let paragraph)?: return paragraph.tags
        case .picture(let picture)?: return picture.tags
        case .file(let file)?: return file.tags
        case .table(_, let tags)?: return tags
        case nil: return []
        }
    }

    /// Adds a paragraph that is in no list.
    private mutating func append(_ paragraph: OneNoteParagraph, to gathered: inout GatheredBlocks) {
        if paragraph.isAligned { findings.add(.simplified, "a paragraph that is centered or set to the right is written to the left") }
        let style = paragraph.styleName.lowercased()
        if style == OneNoteMarkdown.codeStyle {
            if gathered.code.isEmpty { gathered.endLines() }
            gathered.code += code(of: paragraph)
            return
        }
        let content = line(of: paragraph)
        // An empty line parts what is around it.
        guard !MarkdownInlineNormalizer.isBlank(content) else { return gathered.endLines() }
        if let level = OneNoteMarkdown.headingLevel(paragraph.styleName) {
            gathered.endLines()
            gathered.blocks.append(.heading(level: level, content))
        } else if style == OneNoteMarkdown.quoteStyle {
            if gathered.quote.isEmpty { gathered.endLines() } else { gathered.quote.append(.lineBreak) }
            gathered.quote += content
        } else {
            if gathered.lines.isEmpty { gathered.endLines() } else { gathered.lines.append(.lineBreak) }
            gathered.lines += content
        }
    }

    private mutating func code(of paragraph: OneNoteParagraph) -> [String] {
        if paragraph.runs.contains(where: { $0.style != OneNoteCharacterStyle() }) || !paragraph.tags.isEmpty {
            findings.add(.simplified, "styles, links and tags inside code were left out, as a block of code holds none")
        }
        return OneNoteMarkdown.withLineFeeds(paragraph.plainText).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    /// A line as the item of a list, with the lines below it.
    private mutating func item(_ element: OneNoteElement, checkbox: Bool?) -> MarkdownListItem {
        var own: [MarkdownBlock] = []
        switch element.content {
        case .text(let paragraph)?:
            var gathered = GatheredBlocks()
            append(paragraph, to: &gathered)
            gathered.endLines()
            own = gathered.blocks
        case let content?: own = blocks(of: content)
        case nil: break
        }
        // The text of an item stays its first line, also when it has none.
        if own.isEmpty { own = [.paragraph([])] }
        return MarkdownListItem(checkbox: checkbox, blocks: own + blocks(of: element.children))
    }

    /// Adds an item to the list before it, or starts one.
    private mutating func append(_ item: MarkdownListItem, list: OneNoteList?, numbers: inout [[UInt16]: Int], to gathered: inout GatheredBlocks) {
        gathered.endLines()
        guard let list, let format = list.numberFormat else {
            if gathered.isNumbered { gathered.endList() }
            gathered.isNumbered = false
            gathered.items.append(item)
            return
        }
        if format != 0 { findings.add(.simplified, "letters and Roman numerals before the items of a list became numbers, as Markdown has no others") }
        let next = (numbers[list.pattern] ?? 0).addingReportingOverflow(1).partialValue
        let number = list.restart.map { min(max($0, 0), 999_999_999) } ?? min(next, 999_999_999)
        if !gathered.isNumbered || gathered.pattern != list.pattern || number != next || gathered.items.isEmpty {
            gathered.endList()
            (gathered.isNumbered, gathered.pattern, gathered.firstNumber) = (true, list.pattern, number)
        }
        numbers[list.pattern] = number
        gathered.items.append(item)
    }

    /// The blocks of a picture, a file or a table on a line of its own.
    private mutating func blocks(of content: OneNoteContent) -> [MarkdownBlock] {
        switch content {
        case .text(let paragraph): return [.paragraph(line(of: paragraph))]
        case .picture, .file: return [.paragraph(inlines(of: content))]
        case .table(let rows, let tags): return table(rows) + (tags.isEmpty ? [] : [.paragraph(written(tags, after: []))])
        }
    }

    // MARK: Tables

    /// How many places a table may have beyond its cells: Markdown writes every row as long as the longest.
    private static let maximumEmptyPlaceCount = 20_000

    private mutating func table(_ rows: [[[OneNoteElement]]]) -> [MarkdownBlock] {
        var written: [[[MarkdownInline]]] = []
        for row in rows {
            var cells: [[MarkdownInline]] = []
            for cell in row { cells.append(lines(of: cell)) }
            written.append(cells)
        }
        guard let header = written.first, let columnCount = written.map({ $0.count }).max(), columnCount > 0 else { return [] }
        let cellCount = written.reduce(0) { $0 + $1.count }
        guard written.count.multipliedReportingOverflow(by: columnCount).partialValue - cellCount <= OneNoteMarkdown.maximumEmptyPlaceCount else {
            // Only a damaged or crafted table is like this.
            findings.add(.simplified, "a table with rows of very different lengths was written as lines")
            return written.map { row in .paragraph(Array(row.joined(separator: [.text(" | ")]))) }
        }
        return [.table(header: header, rows: Array(written.dropFirst()))]
    }

    /// The lines of a table's cell, which holds nothing but text and line breaks in Markdown.
    private mutating func lines(of elements: [OneNoteElement]) -> [MarkdownInline] {
        var lines: [[MarkdownInline]] = []
        var numbers: [[UInt16]: Int] = [:]
        for element in elements {
            var line: [MarkdownInline] = []
            if let list = element.list {
                findings.add(.simplified, "a list inside a table's cell was written as lines with their bullets and numbers")
                if list.numberFormat != nil {
                    let number = list.restart ?? (numbers[list.pattern] ?? 0).addingReportingOverflow(1).partialValue
                    numbers[list.pattern] = number
                    line.append(.text("\(number). "))
                } else {
                    line.append(.text("• "))
                }
            }
            if let box = tags(of: element.content).first(where: { $0.isCheckable }) {
                findings.add(.simplified, "a check box inside a table's cell was written as a sign")
                line.append(.text(box.isDone ? "☑ " : "☐ "))
            }
            switch element.content {
            case .table(let rows, _)?:
                findings.add(.simplified, "a table inside a table's cell was written as lines")
                for row in rows {
                    var cells: [[MarkdownInline]] = []
                    for cell in row { cells.append(self.lines(of: cell)) }
                    lines.append(Array(cells.joined(separator: [.text(" / ")])))
                }
            case let content?: line += inlines(of: content)
            case nil: break
            }
            if !line.isEmpty { lines.append(line) }
            let below = self.lines(of: element.children)
            if !below.isEmpty { lines.append(below) }
        }
        return Array(lines.joined(separator: [.lineBreak]))
    }

    // MARK: A line

    private mutating func inlines(of content: OneNoteContent) -> [MarkdownInline] {
        switch content {
        case .text(let paragraph): return line(of: paragraph)
        case .picture(let picture):
            var result = [embed(picture.file, name: picture.name.isEmpty ? "picture" : picture.name, label: picture.description)]
            if let address = picture.address {
                result.append(.text(" "))
                result += link(to: address, label: [.text(address)])
            }
            return written(picture.tags, after: result)
        case .file(let file): return written(file.tags, after: [embed(file.file, name: file.name.isEmpty ? "file" : file.name, label: "")])
        case .table: return []
        }
    }

    /// The embedded file, or its mark when the section does not hold it.
    private mutating func embed(_ file: OneNoteStoredFile, name: String, label: String) -> MarkdownInline {
        guard let target = links.files[file] else {
            var reason = "its data is not beside the section"
            if case .missing(let why) = file { reason = why }
            findings.add(.leftOut, "a picture or file that is not there was marked in its place (\(name)): \(reason)")
            return .emphasis([.text("(not in the export: \(name))")])
        }
        // A number alone would be read as the picture's width.
        let isShown = label.contains { !$0.isNumber && $0 != "x" }
        return .wikiLink(target: target, label: isShown ? label : nil, isEmbed: true)
    }

    /// `content` with the note tags that are no check box after it, and what a check box says besides.
    private func written(_ tags: [OneNoteTag], after content: [MarkdownInline]) -> [MarkdownInline] {
        var result = content
        for tag in tags {
            if !tag.isPlainCheckBox, let name = links.tags[tag.label] {
                if !result.isEmpty { result.append(.text(" ")) }
                result.append(.markdown("#" + name))
            }
            if let dueDate = tag.dueDate.flatMap(day) { result.append(.text(" (due \(dueDate))")) }
        }
        return result
    }

    private static func withLineFeeds(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { [0xB, 0xD, 0x2028, 0x2029].contains($0.value) }) else { return text }
        return text.replacingEvery("\r\n", with: "\n").replacingEvery("\r", with: "\n").replacingEvery("\u{B}", with: "\n")
            .replacingEvery("\u{2028}", with: "\n").replacingEvery("\u{2029}", with: "\n")
    }

    /// The text of a link's address, hidden before the text that shows it. OneNote keeps it as Word does: `HYPERLINK "address"`,
    /// after one of its own marks. The published format says that hidden text and links exist (2.3.75 to 2.3.77), not this.
    private static func hiddenAddress(in text: String) -> (address: String, rest: String)? {
        let code = OneNoteParagraph.withoutMarks(text)
        guard code.trimmingSpaces().uppercased().hasPrefix("HYPERLINK"), let open = code.firstIndex(of: "\"") else { return nil }
        let after = code[code.index(after: open)...]
        guard let close = after.firstIndex(of: "\"") else { return nil }
        return (String(after[..<close]), String(after[after.index(after: close)...]))
    }

    /// The content of a paragraph: its runs with their styles and links, and its tags.
    private mutating func line(of paragraph: OneNoteParagraph) -> [MarkdownInline] {
        var result: [MarkdownInline] = []
        var linked: (address: String, label: [MarkdownInline])?
        var hidden = ""
        func endLink(_ converter: inout OneNoteMarkdown) {
            if let link = linked { result += converter.link(to: link.address, label: link.label) }
            linked = nil
        }
        func endHidden(_ converter: inout OneNoteMarkdown) {
            guard !hidden.isEmpty else { return }
            if let address = OneNoteMarkdown.hiddenAddress(in: hidden) {
                endLink(&converter)
                linked = (address.address, [])
                hidden = address.rest
            }
            if !OneNoteParagraph.withoutMarks(hidden).trimmingSpaces().isEmpty { converter.findings.add(.leftOut, "text OneNote keeps hidden was left out") }
            hidden = ""
        }
        for run in paragraph.runs {
            var text = run.text
            if run.style.isHidden {
                hidden += text
                continue
            }
            endHidden(&self)
            if run.style.isLink, text.unicodeScalars.first.map(OneNoteParagraph.isMark) == true, let address = OneNoteMarkdown.hiddenAddress(in: text) {
                endLink(&self)
                linked = (address.address, [])
                text = address.rest
            }
            if run.style.isMath {
                findings.add(.simplified, "a formula was written as its text: the published format does not say how OneNote builds one")
            } else if run.style.isObject || text.contains(text: "\u{FFFC}") {
                findings.add(.leftOut, "an object inside a line of text was left out")
                text = text.replacingEvery("\u{FFFC}", with: "")
            }
            text = OneNoteMarkdown.withLineFeeds(OneNoteParagraph.withoutMarks(text))
            guard !text.isEmpty else { continue }
            if linked != nil, run.style.isLink {
                linked?.label += styled(plain(text), run.style)
            } else {
                endLink(&self)
                result += styled(PlainText.inlines(text), run.style)
            }
        }
        endHidden(&self)
        endLink(&self)
        return written(paragraph.tags, after: result)
    }

    /// `text` with its line breaks, the addresses in it left as text.
    private func plain(_ text: String) -> [MarkdownInline] {
        var inlines: [MarkdownInline] = []
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if index > 0 { inlines.append(.lineBreak) }
            if !line.isEmpty { inlines.append(.text(String(line))) }
        }
        return inlines
    }

    private func styled(_ inlines: [MarkdownInline], _ style: OneNoteCharacterStyle) -> [MarkdownInline] {
        var result = inlines
        if style.isSuperscript || style.isSubscript {
            let element = style.isSuperscript ? "sup" : "sub"
            result = [.markdown("<\(element)>")] + result + [.markdown("</\(element)>")]
        }
        if style.isStruckOut { result = [.strikethrough(result)] }
        if style.isUnderlined, !style.isLink { result = [.underline(result)] }
        if style.isItalic { result = [.emphasis(result)] }
        if style.isBold { result = [.strong(result)] }
        if !style.isLink, let color = style.color?.textColor { result = [.textColor(color, result)] }
        if let name = style.highlight?.backgroundName { result = CSSColor.highlighted(result, colorName: name) }
        return result
    }

    // MARK: Links

    /// The link to `address`, shown as `label`: a page of the import by its note's name.
    private mutating func link(to address: String, label: [MarkdownInline]) -> [MarkdownInline] {
        let shown = MarkdownInlineNormalizer.isBlank(label) ? [.text(address)] : label
        guard address.lowercased().hasPrefix("onenote:") else {
            if case .address(let outside) = WebReference.outside(address) { return [.link(destination: outside, label: shown)] }
            findings.add(.simplified, "a link that leads nowhere outside the computer it was made on was written as its text")
            return shown
        }
        guard let identifier = OneNoteMarkdown.identifier("page-id", in: address), let page = links.pages[identifier] else {
            findings.add(.simplified, "a link to a page, section or notebook that was not imported still opens OneNote")
            return [.link(destination: address, label: shown)]
        }
        if OneNoteMarkdown.identifier("object-id", in: address) != nil { findings.add(.simplified, "a link to a paragraph leads to its page") }
        let text = MarkdownInlineNormalizer.plainText(of: label).trimmingSpacesAndLineBreaks()
        let name = text.isEmpty || text == address ? page.name : text
        return [.wikiLink(target: page.target, label: name == page.target ? nil : name, isEmbed: false)]
    }

    /// The GUID an address of OneNote names its page or paragraph by: `…&page-id={GUID}&…`.
    private static func identifier(_ name: String, in address: String) -> OneNoteGUID? {
        let lowered = address.lowercased()
        guard let place = lowered.range(ofText: name + "=") else { return nil }
        let rest = lowered[place.upperBound...]
        return OneNoteGUID(rest.hasPrefix("%7b") ? rest.dropFirst(3) : rest)
    }
}
