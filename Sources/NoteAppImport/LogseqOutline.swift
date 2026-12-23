/**
 * File: LogseqOutline.swift
 * -------------------------
 * Layer: Note apps
 * Description: Reads a Logseq page into its properties, its blocks with their own properties and their nesting, and the
 *              text that stands outside any block.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import ImporterCore

/// One block of a Logseq page: its lines without the bullet, its properties apart from them.
struct LogseqBlock {
    var lines: [String] = []
    var properties: [(name: String, value: String)] = []
    var children: [LogseqBlock] = []

    /// The value of the property `name`.
    func property(_ name: String) -> String? {
        properties.first(where: { $0.name.lowercased() == name })?.value
    }
}

/// A Logseq page.
struct LogseqPage {
    /// A part of the page: blocks next to each other, or text outside them, as pages brought into Logseq from elsewhere
    /// hold it.
    enum Part {
        case blocks([LogseqBlock])
        case text([String])
    }

    /// The lines of the page's YAML properties, which Logseq reads too.
    var header: [String]?
    var properties: [(name: String, value: String)] = []
    var parts: [Part] = []
    /// Whether blocks were nested deeper than they are read.
    var isTooDeep = false

    /// The deepest blocks are nested; those further in are kept at that level.
    static let maximumDepth = 100

    /// The value of the page's property `name`.
    func property(_ name: String) -> String? {
        properties.first(where: { $0.name.lowercased() == name })?.value
    }

    init(_ text: String) {
        let split = NoteHeader.split(text)
        header = split.lines
        var flat: [(depth: Int, block: LogseqBlock)] = []
        var loose: [String] = []
        // The indents of the blocks the current line may be in, from the outermost.
        var indents: [Int] = []
        var contentIndent = 0
        var isInBlock = false
        var isInFence = false
        var isAfterBlank = false

        func flushLoose() {
            while loose.last?.trimmingSpaces().isEmpty == true { loose.removeLast() }
            if !loose.isEmpty { parts.append(.text(loose)) }
            loose = []
        }
        func flushBlocks() {
            var index = 0
            if !flat.isEmpty { parts.append(.blocks(LogseqPage.tree(flat, from: &index, depth: 0))) }
            flat = []
            indents = []
            isInBlock = false
        }

        var isAtStart = true
        for line in split.body.split(separator: "\n", omittingEmptySubsequences: false) {
            let fence = MarkdownRewriter.fenceRun(in: line, allowsMarkers: !isInFence)
            defer { if fence != nil { isInFence.toggle() } }
            let isBlank = line.allSatisfy { $0.isWhitespace }
            defer { isAfterBlank = isBlank && !isInFence }
            if !isInFence, let bullet = LogseqPage.bullet(of: line) {
                flushLoose()
                isAtStart = false
                while let last = indents.last, last >= bullet.indent { indents.removeLast() }
                let depth = min(indents.count, LogseqPage.maximumDepth)
                if indents.count > LogseqPage.maximumDepth { isTooDeep = true }
                indents.append(bullet.indent)
                contentIndent = bullet.indent + 2
                flat.append((depth, LogseqBlock(lines: [bullet.text])))
                isInBlock = true
            } else if isInBlock, isInFence || !(isAfterBlank && !isBlank && LogseqPage.indent(of: line) == 0), isInFence || !(OutlineWriter.isHeading(String(line))) {
                flat[flat.count - 1].block.lines.append(LogseqPage.dropping(contentIndent, from: line))
            } else if !isBlank || isInFence {
                flushBlocks()
                if isAtStart, !isInFence, fence == nil, let property = OutlineProperty.read(line, allowsSpaces: false) {
                    properties.append(property)
                } else {
                    isAtStart = false
                    loose.append(String(line))
                }
            } else if !loose.isEmpty {
                loose.append("")
            }
        }
        flushLoose()
        flushBlocks()
        for index in parts.indices {
            if case .blocks(var blocks) = parts[index] {
                for position in blocks.indices { blocks[position].separateProperties() }
                parts[index] = .blocks(blocks)
            }
        }
        // A page may keep its properties in its first block, which holds nothing else then.
        if properties.isEmpty, case .blocks(var blocks)? = parts.first, let first = blocks.first, first.lines.allSatisfy({ $0.trimmingSpaces().isEmpty }),
            first.children.isEmpty, !first.properties.isEmpty
        {
            properties = first.properties
            blocks.removeFirst()
            parts[0] = .blocks(blocks)
        }
    }

    /// Every block of the page, from the first to the last.
    func forEachBlock(_ body: (LogseqBlock) -> Void) {
        func visit(_ block: LogseqBlock) {
            body(block)
            for child in block.children { visit(child) }
        }
        for part in parts {
            if case .blocks(let blocks) = part { for block in blocks { visit(block) } }
        }
    }

    private static func tree(_ flat: [(depth: Int, block: LogseqBlock)], from index: inout Int, depth: Int) -> [LogseqBlock] {
        var blocks: [LogseqBlock] = []
        while index < flat.count, flat[index].depth >= depth {
            var block = flat[index].block
            index += 1
            if index < flat.count, flat[index].depth > depth { block.children = tree(flat, from: &index, depth: depth + 1) }
            blocks.append(block)
        }
        return blocks
    }

    /// The indent and the text of a line that starts a block. A tab counts as four spaces, which only compares lines.
    private static func bullet(of line: Substring) -> (indent: Int, text: String)? {
        let rest = line.drop(while: { $0 == " " || $0 == "\t" })
        guard rest.first == "-", rest.count == 1 || rest.dropFirst().first == " " else { return nil }
        return (indent(of: line), String(rest.dropFirst(2)))
    }

    private static func indent(of line: Substring) -> Int {
        line.prefix(while: { $0 == " " || $0 == "\t" }).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
    }

    /// `line` without the first `width` columns of its indent.
    private static func dropping(_ width: Int, from line: Substring) -> String {
        var rest = line
        var left = width
        while left > 0, let first = rest.first, first == " " || first == "\t" {
            left -= first == "\t" ? 4 : 1
            rest = rest.dropFirst()
        }
        return String(rest)
    }
}

extension LogseqBlock {
    /// Takes the lines `name:: value` out of the block's text, those in code left, for it and the blocks in it.
    fileprivate mutating func separateProperties() {
        var kept: [String] = []
        var isInFence = false
        for line in lines {
            let isFence = MarkdownRewriter.fenceRun(in: line, allowsMarkers: false) != nil
            if !isFence, !isInFence, let property = OutlineProperty.read(line, allowsSpaces: false) {
                properties.append(property)
            } else {
                kept.append(line)
            }
            if isFence { isInFence.toggle() }
        }
        lines = kept
        for index in children.indices { children[index].separateProperties() }
    }
}
