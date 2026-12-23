/**
 * File: OutlineReferences.swift
 * -----------------------------
 * Layer: Note apps
 * Description: The pages and blocks that the outlines of Roam Research and Logseq refer to, and the links to them: a
 *              page by its title, a block by its identifier in its page, and the properties written at the start of a
 *              page.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import ImporterCore

/// Where the pages and the blocks of an outline are in the vault.
struct OutlineReferences {
    /// A block other blocks refer to.
    struct Block {
        /// What a link to it names: its note and its identifier there.
        var target: String
        /// Its text without markup, for a reference in the middle of a sentence.
        var text: String
    }

    /// The link target of each page, by its title as written and by its title in lowercase.
    private var pages: [String: String] = [:]
    /// The blocks referred to, by the app's identifier of them.
    var blocks: [String: Block] = [:]

    /// Adds a page, unless another has its title already.
    mutating func addPage(titled title: String, target: String) {
        if pages[title] == nil { pages[title] = target }
        let lowered = title.lowercased()
        if pages[lowered] == nil { pages[lowered] = target }
    }

    /// The link target of the page `title`, `nil` when the import holds no such page.
    func page(titled title: String) -> String? {
        pages[title] ?? pages[title.lowercased()]
    }

    /// A link to the page `title`, showing `label` or the title itself. A page the import does not hold keeps its link,
    /// which creates its note as a link to a new page does in the app.
    func pageLink(to title: String, label: String? = nil, isEmbed: Bool = false) -> String {
        let shown = label.flatMap { $0.isEmpty ? nil : $0 } ?? title
        if let target = page(titled: title) { return MarkdownRewriter.wikiLink(target, label: shown, isEmbed: isEmbed) }
        if let day = DailyNoteTitle.date(ofTitle: title) { return MarkdownRewriter.wikiLink(day, label: shown, isEmbed: isEmbed) }
        return MarkdownRewriter.wikiLink(VaultFileName.stem(forTitle: title), label: shown, isEmbed: isEmbed)
    }

    /// A link to the block `identifier`, showing `label` or the block's text. `nil` for a block the import does not hold.
    func blockLink(to identifier: String, label: String? = nil, isEmbed: Bool = false) -> String? {
        guard let block = blocks[identifier] else { return nil }
        return MarkdownRewriter.wikiLink(block.target, label: isEmbed ? nil : label.flatMap { $0.isEmpty || $0 == "*" ? nil : $0 } ?? block.text, isEmbed: isEmbed)
    }

    /// `identifier` as Obsidian's block identifiers are written: letters, digits and hyphens.
    static func blockIdentifier(_ identifier: String) -> String {
        String(identifier.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }

    /// The first line of a block without its markup, cut near 100 characters.
    static func plainText(_ text: String) -> String {
        let first = text.split(separator: "\n").first.map(String.init) ?? ""
        var plain = first
        for mark in ["{{[[TODO]]}}", "{{[[DONE]]}}", "[[", "]]", "((", "))", "**", "__", "^^", "==", "~~", "`", "{{", "}}"] { plain = plain.replacingEvery(mark, with: "") }
        plain = String(plain.drop(while: { $0 == "#" || $0 == " " })).trimmingSpaces()
        guard plain.count > 100 else { return plain }
        let cut = plain.prefix(100)
        return String(cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut) + "…"
    }

    /// The names a value lists as tags or other names of a page: `#a [[b c]], d`.
    static func names(in value: String) -> [String] {
        let line = MarkdownLine(value)
        var names: [String] = []
        var current = ""
        func flush() {
            let name = current.trimmingSpaces()
            if !name.isEmpty { names.append(name) }
            current = ""
        }
        var index = 0
        while index < line.characters.count {
            let character = line.characters[index]
            if character == "[", let inside = line.insideDoubled(at: index) {
                if current.trimmingSpaces() == "#" { current = "" }
                flush()
                names.append(line.text(inside))
                index = inside.upperBound + 2
            } else if character == "," || (character == "#" && (index == 0 || line.characters[index - 1].isWhitespace)) {
                flush()
                index += 1
            } else if character.isWhitespace, value.contains("#"), !current.trimmingSpaces().isEmpty {
                flush()
                index += 1
            } else {
                current.append(character)
                index += 1
            }
        }
        flush()
        return names
    }

    /// Writes the page property `name` with its value, `written` as the page has it and `converted` with its links leading
    /// into the vault. Tags and other names of the page go where the vault keeps them.
    static func set(_ name: String, written: String, converted: String, in frontMatter: inout FrontMatter, session: inout ImportSession) {
        switch name.lowercased() {
        case "tags", "tag":
            let tags = session.tags(existing(frontMatter["tags"]) + names(in: written))
            if !tags.isEmpty { frontMatter.set("tags", to: .list(tags)) }
        case "alias", "aliases":
            let known = existing(frontMatter["aliases"])
            let added = names(in: written).filter { !known.contains($0) }
            if !(known + added).isEmpty { frontMatter.set("aliases", to: .list(known + added)) }
        default:
            frontMatter.set(name, to: OutlineProperty.value(converted))
        }
    }

    private static func existing(_ value: PropertyValue?) -> [String] {
        if case .list(let names)? = value { return names }
        return []
    }
}
