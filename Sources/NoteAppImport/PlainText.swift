/**
 * File: PlainText.swift
 * ---------------------
 * Layer: Note apps
 * Description: Plain text written as Markdown that reads as written: its lines kept, its web addresses links, and the
 *              tags a note is known to carry left as tags.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import ImporterCore

/// Plain text of a note, as inline content.
enum PlainText {
    /// The inline content of `text`: its lines apart, the web addresses in it as links, the rest escaped so that it reads
    /// as written. A `#word` in `tags` stays a tag.
    static func inlines(_ text: String, tags: Set<String> = []) -> [MarkdownInline] {
        var result: [MarkdownInline] = []
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if index > 0 { result.append(.lineBreak) }
            var pending = ""
            var isFirst = true
            for word in line.split(separator: " ", omittingEmptySubsequences: false) {
                if !isFirst { pending += " " }
                isFirst = false
                if let address = webAddress(startingIn: word) {
                    pending += address.before
                    if !pending.isEmpty { result.append(.text(pending)) }
                    result.append(.link(destination: address.address, label: [.text(address.address)]))
                    pending = address.after
                } else if word.hasPrefix("#"), tags.contains(String(word.dropFirst())) {
                    if !pending.isEmpty { result.append(.text(pending)) }
                    result.append(.markdown(String(word)))
                    pending = ""
                } else {
                    pending += word
                }
            }
            if !pending.isEmpty { result.append(.text(pending)) }
        }
        return result
    }

    /// The web address in a word, without the punctuation before and after it that is the sentence's.
    private static func webAddress(startingIn word: Substring) -> (before: String, address: String, after: String)? {
        guard word.contains(":"), let start = word.range(ofText: "http://")?.lowerBound ?? word.range(ofText: "https://")?.lowerBound else { return nil }
        var end = word.endIndex
        while end > start, let last = word[..<end].last, ".,;:!?'\"»”’>".contains(last) || (last == ")" && !word[start..<end].contains("(")) {
            end = word.index(before: end)
        }
        let address = String(word[start..<end])
        guard WebAddress(address) != nil else { return nil }
        return (String(word[..<start]), address, String(word[end...]))
    }

    /// A title made from the first line of `text` that holds something, cut at a word near 60 characters. `nil` for a
    /// text without any.
    static func title(from text: String) -> String? {
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingSpacesAndLineBreaks()
            guard !trimmed.isEmpty else { continue }
            guard trimmed.count > 60 else { return trimmed }
            let cut = trimmed.prefix(60)
            return String(cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut)
        }
        return nil
    }
}
