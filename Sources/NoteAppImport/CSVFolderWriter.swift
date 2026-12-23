/**
 * File: CSVFolderWriter.swift
 * ---------------------------
 * Layer: Note apps
 * Description: Writes a CSV table as a base over a folder of notes, a note a row: the kind of each column (number, check
 *              box, date, tags, text) read from its values, and a column of long text as the notes' content.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import ImporterCore

enum CSVFolderWriter {
    /// How a column's values are written.
    enum ColumnKind: Equatable {
        case text
        /// Numbers, with a comma for the decimal sign when `hasDecimalComma`.
        case number(hasDecimalComma: Bool)
        case checkbox
        case isoDate
        /// Dates of three numbers with the year last, the day before the month or after it.
        case numericDate(dayFirst: Bool)
        case tags
        case list
    }

    /// Writes `file` as a base in `folder` and its rows as notes in a folder beside it.
    static func write(_ file: ExportFile, in folder: VaultPath, session: inout ImportSession) async throws {
        let text: ExportText
        do {
            text = ExportText(try await file.contents(maximumSize: 64 * 1_048_576))
        } catch {
            session.record(.failed, at: nil, "\(file.origin) could not be read: \(ImportReport.text(describing: error)).")
            return
        }
        let separator = PlainFilesImporter.pathExtension(of: file) == "tsv" ? "\t" : CSVTable.separator(of: text.text)
        let table = CSVTable(text.text, separator: separator)
        let rows = table.rows.filter { $0.contains { !$0.trimmingSpacesAndLineBreaks().isEmpty } }
        guard !table.header.isEmpty else {
            session.record(.failed, at: nil, "\(file.origin) holds no table.")
            return
        }
        let name = PlainFilesImporter.stem(of: file)
        let basePath = try await session.claimBase(named: name, in: folder)
        let rowsFolder = try await session.claimFolder(named: name, in: folder)
        if let finding = text.finding { session.record(.simplified, at: basePath, finding) }
        if table.endsInsideQuotes {
            session.record(.failed, at: basePath, "the table ends inside a quoted value: it was cut short, or a quote in it is not closed, and its last row may be wrong")
        }

        let columns = columnNames(table.header, width: rows.map { row in row.count }.max() ?? 0)
        let titleColumn = columns.firstIndex { ["name", "title"].contains($0.lowercased()) } ?? 0
        let bodyColumn = columns.firstIndex { ["content", "body", "text", "markdown"].contains($0.lowercased()) && $0 != columns[titleColumn] }
        let hasDecimalComma = separator == ";"
        let kinds = columns.indices.map { index in
            kind(ofColumn: columns[index], values: rows.map { index < $0.count ? $0[index].trimmingSpacesAndLineBreaks() : "" }, mayHaveDecimalComma: hasDecimalComma)
        }
        for (index, column) in columns.enumerated() where kinds[index] == .text {
            let values = rows.compactMap { index < $0.count ? $0[index].trimmingSpaces() : nil }.filter { !$0.isEmpty }
            if !values.isEmpty, index != titleColumn, index != bodyColumn, values.allSatisfy({ dateNumbers($0) != nil }) {
                session.record(.simplified, at: basePath, "the dates in the column “\(column)” may be day/month or month/day, so they were kept as text")
            }
        }
        let names = columns.indices.map { propertyName(columns[$0], kind: kinds[$0]) }

        var keepsTitles = false
        for row in rows {
            if session.isCancelled() { return }
            func value(_ index: Int) -> String { index < row.count ? ExportText.withLineFeeds(row[index]).trimmingSpacesAndLineBreaks() : "" }
            let title = value(titleColumn).isEmpty ? VaultFileName.untitledStem : value(titleColumn)
            let path = try await session.claimNote(titled: title, in: rowsFolder)
            var frontMatter = FrontMatter()
            ImportSession.keepTitle(title, of: path, in: &frontMatter)
            if !frontMatter.isEmpty { keepsTitles = true }
            for index in columns.indices where index != titleColumn && index != bodyColumn && !value(index).isEmpty {
                if let written = property(value(index), kind: kinds[index], session: &session) { frontMatter.set(names[index], to: written) }
            }
            do {
                try await session.writeNote(frontMatter, body: bodyColumn.map(value) ?? "", at: path)
            } catch {
                session.record(.failed, at: path, "the note could not be written: \(ImportReport.text(describing: error)).")
            }
        }

        // A row whose title no file can be named, or that shares it with another, shows it by a formula, as a link.
        let titleKey = keepsTitles ? "formula.title" : "file.name"
        var order = [titleKey]
        for index in columns.indices where index != titleColumn && index != bodyColumn && !order.contains(names[index]) { order.append(names[index]) }
        let base = BaseFile(folder: rowsFolder, displayNames: [(titleKey, columns[titleColumn])],
                            views: [BaseFile.View(type: "table", name: name.isEmpty ? "Table" : name, order: order)],
                            formulas: keepsTitles ? [("title", "file.asLink(if(note.title, note.title, file.basename))")] : [])
        try await session.writeBase(base, at: basePath)
    }

    /// The columns' names: each on one line, one without a name numbered, and a second of the same name told apart.
    static func columnNames(_ header: [String], width: Int) -> [String] {
        var names: [String] = []
        var taken = VaultFolderNames()
        for index in 0..<max(header.count, min(width, 1_000)) {
            let written = index < header.count ? header[index].split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") : ""
            names.append(taken.claim(stem: written.isEmpty ? "Column \(index + 1)" : written))
        }
        return names
    }

    /// The property a column's values are written in. `title` holds the titles no file can be named.
    private static func propertyName(_ column: String, kind: ColumnKind) -> String {
        switch kind {
        case .tags: return "tags"
        case .list: return "aliases"
        default: return column.lowercased() == "title" ? "Title (column)" : column
        }
    }

    /// The kind that every value of a column fits, `text` when none does.
    static func kind(ofColumn name: String, values: [String], mayHaveDecimalComma: Bool) -> ColumnKind {
        switch name.lowercased() {
        case "tags", "tag", "labels", "keywords": return .tags
        case "aliases", "alias": return .list
        default: break
        }
        let values = values.filter { !$0.isEmpty }
        guard !values.isEmpty else { return .text }
        if values.allSatisfy({ OutlineProperty.plainNumber($0) != nil }) { return .number(hasDecimalComma: false) }
        if mayHaveDecimalComma, values.allSatisfy({ !$0.contains(".") && OutlineProperty.plainNumber($0.replacingEvery(",", with: ".")) != nil }) {
            return .number(hasDecimalComma: true)
        }
        if values.allSatisfy({ checkbox($0) != nil }) { return .checkbox }
        if values.allSatisfy({ $0.contains("-") && CivilDateTime.reading(iso8601: $0) != nil }) { return .isoDate }
        let numbers = values.compactMap(dateNumbers)
        if numbers.count == values.count {
            let dayFirst = numbers.allSatisfy { CivilDateTime(year: $0.year, month: $0.second, day: $0.first) != nil }
            let monthFirst = numbers.allSatisfy { CivilDateTime(year: $0.year, month: $0.first, day: $0.second) != nil }
            // Dates that fit both ways and differ are told apart by nothing in the file.
            if dayFirst != monthFirst { return .numericDate(dayFirst: dayFirst) }
            if dayFirst, numbers.allSatisfy({ $0.first == $0.second }) { return .numericDate(dayFirst: true) }
        }
        return .text
    }

    private static func checkbox(_ text: String) -> Bool? {
        switch text.lowercased() {
        case "true", "yes", "checked": return true
        case "false", "no", "unchecked": return false
        default: return nil
        }
    }

    /// The numbers of a date written `5/1/2023`, `05.01.2023` or `05-01-2023`.
    static func dateNumbers(_ text: String) -> (first: Int, second: Int, year: Int)? {
        for separator: Character in ["/", ".", "-"] {
            let parts = text.split(separator: separator, omittingEmptySubsequences: false)
            guard parts.count == 3, (1...2).contains(parts[0].count), (1...2).contains(parts[1].count), parts[2].count == 4,
                parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }), let first = Int(parts[0]), let second = Int(parts[1]), let year = Int(parts[2])
            else { continue }
            return (first, second, year)
        }
        return nil
    }

    private static func property(_ value: String, kind: ColumnKind, session: inout ImportSession) -> PropertyValue? {
        switch kind {
        case .text: return .text(value)
        case .number(let hasDecimalComma): return .number(hasDecimalComma ? value.replacingEvery(",", with: ".") : value)
        case .checkbox: return checkbox(value).map { .checkbox($0) }
        case .isoDate: return session.dateTime(iso8601: value)
        case .numericDate(let dayFirst):
            guard let numbers = dateNumbers(value) else { return .text(value) }
            return CivilDateTime(year: numbers.year, month: dayFirst ? numbers.second : numbers.first, day: dayFirst ? numbers.first : numbers.second)
                .map { .date($0.dateText) }
        case .tags:
            let tags = session.tags(listed(value))
            return tags.isEmpty ? nil : .list(tags)
        case .list:
            let names = listed(value).map { $0.trimmingSpacesAndLineBreaks() }.filter { !$0.isEmpty }
            return names.isEmpty ? nil : .list(names)
        }
    }

    private static func listed(_ value: String) -> [String] {
        value.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isNewline }).map(String.init)
    }
}
