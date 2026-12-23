/**
 * File: CSVTable.swift
 * --------------------
 * Layer: Core
 * Description: Reads a CSV table (RFC 4180: commas, double quotes, line breaks inside quoted fields), as exports
 *              write their databases, and the tables other programs separate by semicolons or tabs.
 *
 * Authors: Bahey Shalash
 * Version: 0.2
 * Date: 22/12/2026
 */

/// A CSV table: its header and its rows.
public struct CSVTable: Equatable, Sendable {
    /// The names of the columns, from the first line.
    public let header: [String]
    /// The rows after the header, each with as many fields as it had.
    public let rows: [[String]]
    /// Whether the text ended inside a quoted field: the table was cut short, or a quote in it is unpaired.
    public let endsInsideQuotes: Bool

    /// The table of `text`, its fields separated by `separator`, a byte order mark at its start ignored.
    public init(_ text: String, separator: Unicode.Scalar = ",") {
        var records: [[String]] = []
        var record: [String] = []
        var field = ""
        var isQuoted = false
        var characters = text.unicodeScalars.makeIterator()
        var pending = characters.next()
        if pending == "\u{FEFF}" { pending = characters.next() }
        var fieldStarted = false
        while let scalar = pending {
            pending = characters.next()
            if isQuoted {
                if scalar == "\"" {
                    if pending == "\"" {
                        field.unicodeScalars.append("\"")
                        pending = characters.next()
                    } else {
                        isQuoted = false
                    }
                } else {
                    field.unicodeScalars.append(scalar)
                }
                continue
            }
            switch scalar {
            case "\"" where field.isEmpty:
                isQuoted = true
                fieldStarted = true
            case separator:
                record.append(field)
                field = ""
                fieldStarted = true
            case "\r", "\n":
                if scalar == "\r", pending == "\n" { pending = characters.next() }
                if fieldStarted || !field.isEmpty || !record.isEmpty {
                    record.append(field)
                    records.append(record)
                }
                record = []
                field = ""
                fieldStarted = false
            default:
                field.unicodeScalars.append(scalar)
                fieldStarted = true
            }
        }
        if fieldStarted || !field.isEmpty || !record.isEmpty {
            record.append(field)
            records.append(record)
        }
        endsInsideQuotes = isQuoted
        header = records.first ?? []
        rows = Array(records.dropFirst())
    }

    /// What separates the fields of `text`: the one of `,`, `;` and the tab that its first line holds most outside
    /// quotes. Spreadsheets write semicolons where a comma is the decimal sign.
    public static func separator(of text: String) -> Unicode.Scalar {
        var counts: [Unicode.Scalar: Int] = [:]
        var isQuoted = false
        for scalar in text.unicodeScalars {
            if scalar == "\"" { isQuoted.toggle() }
            if isQuoted { continue }
            if scalar == "\n" || scalar == "\r" { break }
            if scalar == "," || scalar == ";" || scalar == "\t" { counts[scalar, default: 0] += 1 }
        }
        var best: Unicode.Scalar = ","
        for candidate: Unicode.Scalar in [";", "\t"] where counts[candidate, default: 0] > counts[best, default: 0] { best = candidate }
        return best
    }

    /// The value of `column` in `row`, empty when the row is shorter.
    public func value(_ column: String, in row: [String]) -> String {
        guard let index = header.firstIndex(of: column), index < row.count else { return "" }
        return row[index]
    }
}
