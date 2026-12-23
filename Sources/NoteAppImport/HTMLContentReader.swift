/**
 * File: HTMLContentReader.swift
 * -----------------------------
 * Layer: Note apps
 * Description: Reads the HTML of a note (Evernote's ENML, a saved web page, Google Keep's and Apple Journal's text) into
 *              the importer's blocks: styles from tags and from style attributes, lists, check boxes, tables, code,
 *              quotes, pictures and links, each link and picture placed by the format that holds it.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import ImporterCore

/// Where a link or a picture of a page leads in the vault.
enum ResolvedReference: Equatable {
    /// A file of the vault, by its link target, and the text shown for it when the page gives none.
    case vault(target: String, name: String?)
    /// An address outside the vault, kept as it is.
    case address(String)
    /// A file the export lacks, by its name.
    case missing(String)
    /// Nothing worth a link (a script, a file on the computer the note was made on): its text is kept.
    case none
}

/// What the reader asks the format it reads for.
protocol HTMLReferenceResolving {
    /// Where the link `address` leads, its text being `label`.
    func link(to address: String, label: String) -> ResolvedReference
    /// The picture, sound, film or page shown at `address`.
    func media(at address: String) -> ResolvedReference
    /// The file an ENML note shows by its MD5 checksum.
    func media(withHash hash: String) -> ResolvedReference
    /// The tasks an ENML note shows in the group `identifier`.
    func tasks(inGroup identifier: String) -> [MarkdownListItem]
}

extension HTMLReferenceResolving {
    func media(withHash hash: String) -> ResolvedReference { .missing(hash) }
    func tasks(inGroup identifier: String) -> [MarkdownListItem] { [] }
}

/// Reads HTML into blocks.
///
/// A `div` is a line and a `p` a paragraph, as a browser shows them: lines next to each other are the lines of one
/// paragraph, an empty line between two parts them.
struct HTMLContentReader<Resolver: HTMLReferenceResolving> {
    private let resolver: Resolver
    private(set) var findings = ReaderFindings()
    /// The headings of the page by their `id`, for links inside it.
    private var headings: [String: String] = [:]
    /// Classes whose elements are left out, as the format reads them itself (a journal entry's date and title).
    private let hiddenClasses: [String]

    /// The deepest an importer's page nests: the reader calls itself for each level, on a thread with little room.
    static var maximumDepth: Int { 72 }

    init(resolver: Resolver, hiddenClasses: [String] = []) {
        self.resolver = resolver
        self.hiddenClasses = hiddenClasses
    }

    private func isHidden(_ node: HTMLNode) -> Bool {
        !hiddenClasses.isEmpty && hiddenClasses.contains { node.hasClass($0) }
    }

    /// What a part of a page is, before lines are joined into paragraphs and check boxes into lists.
    private enum Piece {
        case line([MarkdownInline])
        case todo(isChecked: Bool, [MarkdownInline])
        /// A space between two paragraphs.
        case gap
        case block(MarkdownBlock)
    }

    /// The marks standing for a check box until its line is read, characters of Unicode's private use.
    private static var uncheckedMark: MarkdownInline { .markdown("\u{F0000}") }
    private static var checkedMark: MarkdownInline { .markdown("\u{F0001}") }

    /// The blocks of the content of `root`.
    mutating func blocks(of root: HTMLNode) -> [MarkdownBlock] {
        for heading in root.descendants(where: { HTMLContentReader.headingLevel($0.tagName) != nil }) {
            let name = HTMLContentReader.collapsed(heading.textContent).trimmingSpaces()
            for identifier in [heading.attributes["id"], heading.elementChildren.first?.attributes["id"], heading.elementChildren.first?.attributes["name"]] {
                if let identifier, !identifier.isEmpty, !name.isEmpty { headings[identifier] = name }
            }
        }
        return assemble(pieces(of: root.children))
    }

    private static func headingLevel(_ tag: String?) -> Int? {
        guard let tag, tag.count == 2, tag.first == "h", let level = Int(tag.dropFirst()), (1...6).contains(level) else { return nil }
        return level
    }

    // MARK: Blocks

    private static var blockTags: Set<String> {
        ["address", "article", "aside", "blockquote", "body", "center", "dd", "details", "div", "dl", "dt", "en-note", "fieldset", "figure",
         "figcaption", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "html", "li", "main", "nav", "ol", "p", "pre",
         "section", "summary", "table", "tbody", "td", "tfoot", "th", "thead", "tr", "ul"]
    }
    /// Elements that show nothing of the note.
    private static var hiddenTags: Set<String> {
        ["script", "style", "head", "meta", "link", "title", "template", "noscript", "svg", "canvas", "button", "select", "textarea", "colgroup",
         "col", "source", "track", "object", "applet", "map", "area", "base", "param"]
    }

    private static func holdsBlock(_ node: HTMLNode) -> Bool {
        node.firstDescendant(where: { blockTags.contains($0.tagName ?? "") }) != nil
    }

    private mutating func pieces(of nodes: [HTMLNode]) -> [Piece] {
        var result: [Piece] = []
        var run: [HTMLNode] = []
        for node in nodes where !isHidden(node) {
            let tag = node.tagName ?? ""
            if HTMLContentReader.blockTags.contains(tag) {
                flush(&run, into: &result)
                result.append(contentsOf: pieces(ofBlock: node, tag: tag))
            } else if !tag.isEmpty, !HTMLContentReader.hiddenTags.contains(tag), HTMLContentReader.holdsBlock(node) {
                // An inline element around blocks (`<span><div>…</div></span>`): its blocks, the style kept where text has
                // it itself.
                flush(&run, into: &result)
                result.append(contentsOf: pieces(of: node.children))
            } else {
                run.append(node)
            }
        }
        flush(&run, into: &result)
        return result
    }

    private mutating func flush(_ run: inout [HTMLNode], into result: inout [Piece]) {
        guard !run.isEmpty else { return }
        let inlines = inlines(of: run)
        // Spaces between two blocks of the page's source are no line, a line break is one.
        let holdsBreak = inlines.contains(.lineBreak)
        run = []
        if !holdsBreak, MarkdownInlineNormalizer.isBlank(inlines) { return }
        result.append(contentsOf: lines(of: inlines))
    }

    /// Inline content as lines, parted at its line breaks and before each check box. An empty line is a gap.
    private func lines(of inlines: [MarkdownInline]) -> [Piece] {
        var result: [Piece] = []
        var current: [MarkdownInline] = []
        var checkbox: Bool?
        func flush(isEnd: Bool) {
            if let isChecked = checkbox {
                result.append(.todo(isChecked: isChecked, current))
            } else if !MarkdownInlineNormalizer.isBlank(current) {
                result.append(.line(current))
            } else if !isEnd {
                result.append(.gap)
            }
            current = []
            checkbox = nil
        }
        for inline in HTMLContentReader.liftingMarks(inlines) {
            if inline == .lineBreak {
                flush(isEnd: false)
            } else if inline == HTMLContentReader.uncheckedMark || inline == HTMLContentReader.checkedMark {
                if checkbox != nil || !MarkdownInlineNormalizer.isBlank(current) { flush(isEnd: true) }
                current = []
                checkbox = inline == HTMLContentReader.checkedMark
            } else {
                current.append(inline)
            }
        }
        flush(isEnd: true)
        return result
    }

    /// `inlines` with the line breaks and check boxes inside styles brought out of them, the style split around them.
    private static func liftingMarks(_ inlines: [MarkdownInline]) -> [MarkdownInline] {
        inlines.flatMap { inline -> [MarkdownInline] in
            let rebuild: ([MarkdownInline]) -> MarkdownInline
            let children: [MarkdownInline]
            switch inline {
            case .strong(let inner): (children, rebuild) = (inner, { .strong($0) })
            case .emphasis(let inner): (children, rebuild) = (inner, { .emphasis($0) })
            case .strikethrough(let inner): (children, rebuild) = (inner, { .strikethrough($0) })
            case .highlight(let inner): (children, rebuild) = (inner, { .highlight($0) })
            case .underline(let inner): (children, rebuild) = (inner, { .underline($0) })
            case .textColor(let color, let inner): (children, rebuild) = (inner, { .textColor(color, $0) })
            case .backgroundColor(let color, let inner): (children, rebuild) = (inner, { .backgroundColor(color, $0) })
            default: return [inline]
            }
            var result: [MarkdownInline] = []
            var run: [MarkdownInline] = []
            for child in liftingMarks(children) {
                if child == .lineBreak || child == uncheckedMark || child == checkedMark {
                    if !run.isEmpty { result.append(rebuild(run)) }
                    run = []
                    result.append(child)
                } else {
                    run.append(child)
                }
            }
            if !run.isEmpty { result.append(rebuild(run)) }
            return result
        }
    }

    private mutating func pieces(ofBlock element: HTMLNode, tag: String) -> [Piece] {
        if let level = HTMLContentReader.headingLevel(tag) {
            let text = inlines(of: element.children)
            return MarkdownInlineNormalizer.isBlank(text) ? [.gap] : [.block(.heading(level: level, text))]
        }
        switch tag {
        case "p":
            let style = CSSDeclarations(element.attributes["style"])
            let inner = pieces(of: element.children)
            // A paragraph without space around it is a line, as Google's editors write each line.
            let isLine = HTMLContentReader.isZero(style["margin-top"]) && HTMLContentReader.isZero(style["margin-bottom"])
            if isLine { return inner.isEmpty ? [.gap] : inner }
            return [.gap] + inner + [.gap]
        case "ul", "ol", "menu":
            let items = listItems(of: element)
            guard !items.isEmpty else { return [] }
            if tag == "ol" { return [.block(.numberedList(start: Int(element.attributes["start"] ?? "") ?? 1, items))] }
            return [.block(.bulletList(items))]
        case "li":
            return [.block(.bulletList([listItem(of: element, isTodoList: false)]))]
        case "blockquote":
            let inner = assemble(pieces(of: element.children))
            return inner.isEmpty ? [] : [.block(.quote(inner))]
        case "pre":
            return [.block(codeBlock(of: element))]
        case "hr":
            return [.block(.thematicBreak)]
        case "table":
            return table(element)
        case "dt":
            return [.line([.strong(inlines(of: element.children))])]
        case "dd":
            let inner = assemble(pieces(of: element.children))
            return inner.isEmpty ? [] : [.block(.bulletList([MarkdownListItem(blocks: inner)]))]
        case "details":
            let summary = element.elementChildren.first(where: { $0.tagName == "summary" })
            let title = summary.map { inlines(of: $0.children) } ?? []
            let body = assemble(pieces(of: element.children.filter { $0 !== summary }))
            return [.block(.callout(type: "note", title: title, folding: .folded, body: body))]
        case "div":
            let style = CSSDeclarations(element.attributes["style"])
            if HTMLContentReader.isTrue(style.evernote("codeblock")) {
                return [.block(.codeBlock(language: style.evernote("syntaxlanguage") ?? "", code: HTMLContentReader.codeText(of: element)))]
            }
            if HTMLContentReader.isTrue(style.evernote("task-group")) {
                let items = resolver.tasks(inGroup: style.evernote("id") ?? "")
                return items.isEmpty ? [] : [.block(.bulletList(items))]
            }
            // A line without anything on it is the space Evernote leaves between two paragraphs.
            let inner = pieces(of: element.children)
            return inner.isEmpty ? [] : inner
        default:
            return pieces(of: element.children)
        }
    }

    private static func isZero(_ length: String?) -> Bool {
        guard let length else { return false }
        return Double(length.prefix(while: { $0.isNumber || $0 == "." || $0 == "-" })) == 0
    }

    private static func isTrue(_ value: String?) -> Bool {
        value?.lowercased() == "true"
    }

    /// The pieces of a page as blocks: lines next to each other joined into a paragraph, check boxes and lists next to
    /// each other into one list.
    private func assemble(_ pieces: [Piece]) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [MarkdownInline] = []
        var isAfterGap = true
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph)) }
            paragraph = []
        }
        func appendItems(_ items: [MarkdownListItem]) {
            if case .bulletList(let previous)? = blocks.last, !isAfterGap {
                blocks[blocks.count - 1] = .bulletList(previous + items)
            } else {
                blocks.append(.bulletList(items))
            }
        }
        for piece in pieces {
            switch piece {
            case .gap:
                flush()
                isAfterGap = true
                continue
            case .line(let inlines):
                paragraph += (paragraph.isEmpty ? [] : [.lineBreak]) + inlines
            case .todo(let isChecked, let inlines):
                flush()
                appendItems([MarkdownListItem(checkbox: isChecked, blocks: [.paragraph(inlines)])])
            case .block(.bulletList(let items)):
                flush()
                appendItems(items)
            case .block(let block):
                flush()
                blocks.append(block)
            }
            isAfterGap = false
        }
        flush()
        return blocks
    }

    // MARK: Lists

    private mutating func listItems(of list: HTMLNode) -> [MarkdownListItem] {
        let isTodoList = HTMLContentReader.isTrue(CSSDeclarations(list.attributes["style"]).evernote("todo"))
        var items: [MarkdownListItem] = []
        for child in list.children {
            switch child.tagName {
            case "li"?:
                items.append(listItem(of: child, isTodoList: isTodoList))
            case "ul"?, "ol"?, "menu"?:
                // A list right inside a list is nested under the item before it.
                let nested = listItems(of: child)
                guard !nested.isEmpty else { continue }
                let block: MarkdownBlock = child.tagName == "ol" ? .numberedList(start: Int(child.attributes["start"] ?? "") ?? 1, nested) : .bulletList(nested)
                if items.isEmpty { items.append(MarkdownListItem(blocks: [block])) } else { items[items.count - 1].blocks.append(block) }
            case nil where (child.text ?? "").allSatisfy({ $0.isWhitespace }):
                continue
            default:
                let stray = assemble(pieces(of: [child]))
                if !stray.isEmpty { items.append(MarkdownListItem(blocks: stray)) }
            }
        }
        return items
    }

    private mutating func listItem(of element: HTMLNode, isTodoList: Bool) -> MarkdownListItem {
        let checked = CSSDeclarations(element.attributes["style"]).evernote("checked")
        var item = MarkdownListItem(checkbox: checked.map { HTMLContentReader.isTrue($0) } ?? (isTodoList ? false : nil),
                                    blocks: assemble(pieces(of: element.children)))
        // An item that starts with a check box of its own is that check box's item.
        if item.checkbox == nil, case .bulletList(let inner)? = item.blocks.first, inner.count == 1, let checkbox = inner[0].checkbox {
            item = MarkdownListItem(checkbox: checkbox, blocks: inner[0].blocks + item.blocks.dropFirst())
        }
        return item
    }

    // MARK: Code

    private mutating func codeBlock(of element: HTMLNode) -> MarkdownBlock {
        var language = ""
        for node in [element] + element.elementChildren {
            for name in node.classes {
                for prefix in ["language-", "lang-", "brush:"] where name.hasPrefix(prefix) && name.count > prefix.count {
                    language = String(name.dropFirst(prefix.count))
                }
            }
        }
        return .codeBlock(language: language, code: HTMLContentReader.codeText(of: element))
    }

    /// The text of code, its lines parted where the page parts them: line ends, `br` and a `div` a line.
    private static func codeText(of element: HTMLNode) -> String {
        var text = ""
        appendCode(of: element, to: &text)
        return text.replacingEvery("\u{A0}", with: " ")
    }

    private static func appendCode(of element: HTMLNode, to text: inout String) {
        for child in element.children {
            if let written = child.text {
                text += written
            } else if child.tagName == "br" {
                text += "\n"
            } else if ["div", "p", "li"].contains(child.tagName ?? "") {
                if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
                // An empty line is a `div` holding a `br` alone, which is one line end, not two.
                let isBlankLine = child.textContent.isEmpty
                if !isBlankLine { appendCode(of: child, to: &text) }
                if isBlankLine || !text.hasSuffix("\n") { text += "\n" }
            } else {
                appendCode(of: child, to: &text)
            }
        }
    }

    // MARK: Tables

    private mutating func table(_ element: HTMLNode) -> [Piece] {
        var rows: [[HTMLNode]] = []
        var captions: [Piece] = []
        func collect(_ node: HTMLNode) {
            for child in node.elementChildren {
                switch child.tagName {
                case "tr"?:
                    let cells = child.elementChildren.filter { $0.tagName == "td" || $0.tagName == "th" }
                    if !cells.isEmpty { rows.append(cells) }
                case "thead"?, "tbody"?, "tfoot"?: collect(child)
                default: break
                }
            }
        }
        collect(element)
        if let caption = element.elementChildren.first(where: { $0.tagName == "caption" }) { captions = [.line(inlines(of: caption.children)), .gap] }
        guard !rows.isEmpty else { return captions }
        // A table of one cell is a page's layout, not a table.
        if rows.count == 1, rows[0].count == 1 { return captions + [.gap] + pieces(of: rows[0][0].children) + [.gap] }
        var written: [[[MarkdownInline]]] = []
        for row in rows {
            var cells: [[MarkdownInline]] = []
            for cell in row {
                cells.append(cellContent(cell))
                let span = max(1, min(Int(cell.attributes["colspan"] ?? "") ?? 1, 50))
                if span > 1 || (Int(cell.attributes["rowspan"] ?? "") ?? 1) > 1 {
                    findings.add(.simplified, "merged cells of a table were written as separate cells")
                }
                for _ in 1..<span { cells.append([]) }
            }
            written.append(cells)
        }
        return captions + [.gap, .block(.table(header: written[0], rows: Array(written.dropFirst()))), .gap]
    }

    /// A cell's content on one line, as a Markdown table holds no blocks: its lines parted by line breaks, its list items
    /// after a dash.
    private mutating func cellContent(_ cell: HTMLNode) -> [MarkdownInline] {
        let blocks = assemble(pieces(of: cell.children))
        if blocks.count == 1, case .paragraph(let inlines) = blocks[0] { return inlines }
        if blocks.contains(where: { block in
            if case .paragraph = block { return false }
            return true
        }) {
            findings.add(.simplified, "lists, headings and code inside a table's cells were written as lines of text, as a Markdown table holds no blocks")
        }
        return HTMLContentReader.flattened(blocks)
    }

    private static func flattened(_ blocks: [MarkdownBlock]) -> [MarkdownInline] {
        var result: [MarkdownInline] = []
        func append(_ inlines: [MarkdownInline]) {
            guard !inlines.isEmpty else { return }
            result += (result.isEmpty ? [] : [.lineBreak]) + inlines
        }
        func append(_ items: [MarkdownListItem], start: Int?) {
            for (index, item) in items.enumerated() {
                let marker = item.checkbox.map { $0 ? "☑ " : "☐ " } ?? start.map { "\($0 + index). " } ?? "– "
                append([.text(marker)] + flattened(item.blocks))
            }
        }
        for block in blocks {
            switch block {
            case .paragraph(let inlines): append(inlines)
            case .heading(_, let inlines): append([.strong(inlines)])
            case .bulletList(let items): append(items, start: nil)
            case .numberedList(let start, let items): append(items, start: start)
            case .quote(let inner): append(flattened(inner))
            case .callout(_, let title, _, let body): append(title + (title.isEmpty ? [] : [.lineBreak]) + flattened(body))
            case .codeBlock(_, let code):
                for line in code.split(separator: "\n") { append([.code(String(line))]) }
            case .mathBlock(let tex): append([.math(tex)])
            case .thematicBreak: break
            case .table(let header, let rows):
                for row in [header] + rows {
                    append(row.enumerated().flatMap { index, cell in (index > 0 ? [.text(" · ")] : []) + cell })
                }
            }
        }
        return result
    }

    // MARK: Inline content

    /// `text` with each run of spaces and line ends as one space, as HTML shows it. A no-break space is a space.
    private static func collapsed(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        var lastWasSpace = false
        for scalar in text.unicodeScalars {
            let isSpace = scalar == " " || scalar == "\n" || scalar == "\t" || scalar == "\r" || scalar == "\u{A0}" || scalar == "\u{0C}"
            if !isSpace {
                result.append(scalar)
            } else if !lastWasSpace {
                result.append(" ")
            }
            lastWasSpace = isSpace
        }
        return String(result)
    }

    private mutating func inlines(of nodes: [HTMLNode]) -> [MarkdownInline] {
        var result: [MarkdownInline] = []
        for node in nodes where !isHidden(node) {
            if let text = node.text {
                let collapsed = HTMLContentReader.collapsed(text)
                if !collapsed.isEmpty { result.append(.text(collapsed)) }
            } else if let tag = node.tagName, !HTMLContentReader.hiddenTags.contains(tag) {
                result.append(contentsOf: inlines(ofElement: node, tag: tag))
            }
        }
        return result
    }

    private mutating func inlines(ofElement node: HTMLNode, tag: String) -> [MarkdownInline] {
        switch tag {
        case "br": return [.lineBreak]
        case "strong", "b": return [.strong(inlines(of: node.children))]
        case "em", "i", "cite", "dfn", "var": return [.emphasis(inlines(of: node.children))]
        case "del", "s", "strike": return [.strikethrough(inlines(of: node.children))]
        case "u", "ins": return [.underline(inlines(of: node.children))]
        case "code", "kbd", "samp", "tt": return [.code(HTMLContentReader.collapsed(node.textContent))]
        case "sup", "sub": return [.markdown("<\(tag)>")] + inlines(of: node.children) + [.markdown("</\(tag)>")]
        case "mark":
            let name = CSSColor(CSSDeclarations(node.attributes["style"])["background-color"] ?? "")?.backgroundName ?? "yellow"
            return CSSColor.highlighted(inlines(of: node.children), colorName: name)
        case "a": return link(node)
        case "img", "audio", "video", "iframe", "embed", "en-media": return media(node, tag: tag)
        case "en-todo": return [HTMLContentReader.mark(isChecked: HTMLContentReader.isTrue(node.attributes["checked"]))] + inlines(of: node.children)
        case "input":
            return node.attributes["type"]?.lowercased() == "checkbox" ? [HTMLContentReader.mark(isChecked: node.attributes["checked"] != nil)] : []
        case "en-crypt":
            findings.add(.leftOut, "encrypted text was left out: Evernote exports it as encrypted, and only its passphrase opens it")
            return [.emphasis([.text("(encrypted text, not imported)")])]
        case "math":
            if let annotation = node.firstDescendant(where: { $0.tagName == "annotation" }) { return [.math(annotation.textContent)] }
            return inlines(of: node.children)
        default:
            let inner = inlines(of: node.children)
            if HTMLContentReader.blockTags.contains(tag) { return [.lineBreak] + inner + [.lineBreak] }
            return styled(inner, by: node)
        }
    }

    private static func mark(isChecked: Bool) -> MarkdownInline {
        isChecked ? checkedMark : uncheckedMark
    }

    /// `inlines` in the styles of a `span`'s or `font`'s attributes.
    private func styled(_ inlines: [MarkdownInline], by node: HTMLNode) -> [MarkdownInline] {
        guard node.attributes["style"] != nil || node.attributes["color"] != nil, !MarkdownInlineNormalizer.isBlank(inlines) else { return inlines }
        let style = CSSDeclarations(node.attributes["style"])
        var result = inlines
        let weight = style["font-weight"]?.lowercased() ?? ""
        if weight == "bold" || weight == "bolder" || (Int(weight) ?? 400) >= 600 { result = [.strong(result)] }
        if style["font-style"]?.lowercased() == "italic" { result = [.emphasis(result)] }
        let decoration = (style["text-decoration"] ?? style["text-decoration-line"] ?? "").lowercased()
        if decoration.contains(text: "line-through") { result = [.strikethrough(result)] }
        // A link's underline is the link's look.
        if decoration.contains(text: "underline"), node.ancestor(where: { $0.tagName == "a" }) == nil, node.firstDescendant(where: { $0.tagName == "a" }) == nil {
            result = [.underline(result)]
        }
        if node.ancestor(where: { $0.tagName == "a" }) == nil, let color = (style["color"] ?? node.attributes["color"]).flatMap({ CSSColor($0) })?.textColor {
            result = [.textColor(color, result)]
        }
        if let highlight = style.evernote("highlight")?.lowercased(), highlight != "false" {
            let name = highlight == "true" ? CSSColor(style["background-color"] ?? "")?.backgroundName ?? "yellow" : highlight
            result = CSSColor.highlighted(result, colorName: name)
        } else if let name = CSSColor(style["background-color"] ?? style["background"] ?? "")?.backgroundName {
            result = CSSColor.highlighted(result, colorName: name)
        }
        return result
    }

    private mutating func link(_ node: HTMLNode) -> [MarkdownInline] {
        let label = inlines(of: node.children)
        guard let address = node.attributes["href"]?.trimmingSpacesAndLineBreaks(), !address.isEmpty else { return label }
        let text = MarkdownInlineNormalizer.plainText(of: label).trimmingSpaces()
        if address.hasPrefix("#") {
            let identifier = String(address.dropFirst())
            guard let heading = headings[identifier] ?? headings[identifier.percentDecoded ?? identifier] else { return label }
            return [.wikiLink(target: "#" + HTMLContentReader.headingTarget(heading), label: text == heading ? nil : text, isEmbed: false)]
        }
        switch resolver.link(to: address, label: text) {
        case .vault(let target, let name):
            // A picture that is a link to its own file, or to a page, stays a picture.
            if text.isEmpty, !label.isEmpty { return label }
            let shown = text.isEmpty || text == target ? name : text
            return HTMLContentReader.spaced(.wikiLink(target: target, label: shown == target ? nil : shown, isEmbed: false), as: node.textContent)
        case .address(let resolved):
            return [.link(destination: resolved, label: label)]
        case .missing(let name):
            findings.add(.leftOut, "a link to a file the export does not hold (\(name)) was kept as text")
            return label
        case .none:
            findings.add(.simplified, "a link that leads nowhere outside the app or computer it was made on was kept as text")
            return label
        }
    }

    /// A heading's text as a link names it, without the characters that end a link.
    static func headingTarget(_ heading: String) -> String {
        heading.pieces(separatedByAnyOf: "[]|#^").joined(separator: " ").split(separator: " ").joined(separator: " ")
    }

    private static func spaced(_ inline: MarkdownInline, as text: String) -> [MarkdownInline] {
        guard text.contains(where: { !$0.isWhitespace }) else { return [inline] }
        return (text.first?.isWhitespace == true ? [.text(" ")] : []) + [inline] + (text.last?.isWhitespace == true ? [.text(" ")] : [])
    }

    private mutating func media(_ node: HTMLNode, tag: String) -> [MarkdownInline] {
        let reference: ResolvedReference
        if tag == "en-media" {
            reference = resolver.media(withHash: (node.attributes["hash"] ?? "").lowercased())
        } else {
            let source = node.attributes["src"] ?? node.firstDescendant(where: { $0.tagName == "source" })?.attributes["src"]
            guard let source = source?.trimmingSpacesAndLineBreaks(), !source.isEmpty else { return [] }
            reference = resolver.media(at: source)
        }
        switch reference {
        case .vault(let target, _):
            let width = node.attributes["width"].flatMap { Int($0.prefix(while: { $0.isASCII && $0.isNumber })) }
            return [.wikiLink(target: target, label: width.flatMap { (1...10_000).contains($0) && tag != "audio" ? String($0) : nil }, isEmbed: true)]
        case .address(let address):
            if tag == "img" { return [.image(source: address, alternativeText: node.attributes["alt"] ?? "")] }
            return [.link(destination: address, label: [.text(node.attributes["title"] ?? address)])]
        case .missing(let name):
            findings.add(.leftOut, "a picture or file the export does not hold was marked in its place (\(name))")
            return [.emphasis([.text("(not in the export: \(name))")])]
        case .none:
            return []
        }
    }
}
