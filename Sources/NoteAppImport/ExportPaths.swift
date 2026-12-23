/**
 * File: ExportPaths.swift
 * -----------------------
 * Layer: Note apps
 * Description: Paths written in an export's notes: the file a relative address leads to, found without regard to the
 *              case of its name or the way its accents are written.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import ImporterCore

/// Addresses that lead from one file of an export to another.
enum ExportPaths {
    /// The path from the export's top that `address` leads to from a file in `folder`, `nil` for a web address, an empty
    /// one and one that leaves the export. What follows `#` or `?` is left out.
    static func resolved(_ address: String, from folder: some Sequence<String>) -> [String]? {
        var path = Substring(address)
        if let end = path.firstIndex(where: { $0 == "#" || $0 == "?" }) { path = path[..<end] }
        return walk(path.percentDecoded ?? String(path), from: folder) ?? walk(address.percentDecoded ?? address, from: folder)
    }

    private static func walk(_ path: String, from folder: some Sequence<String>) -> [String]? {
        guard !path.isEmpty, WebAddress(path) == nil, !path.hasPrefix("//"), !path.lowercased().hasPrefix("mailto:") else { return nil }
        // An address that starts at the top is the export's top, as a page of a site writes it.
        var components = path.hasPrefix("/") ? [] : Array(folder)
        for part in path.split(whereSeparator: { $0 == "/" || $0 == "\\" }) {
            switch part {
            case ".": continue
            case "..":
                if components.isEmpty { return nil }
                components.removeLast()
            default: components.append(String(part))
            }
        }
        return components.isEmpty ? nil : components
    }

    /// A path as its files are looked up: in lowercase, `/` between its names. Text compares by its characters, so that
    /// an accent written as one character or as two finds the same file.
    static func key(_ components: some Sequence<String>) -> String {
        components.joined(separator: "/").lowercased()
    }

    /// What follows the `#` of an address, its escapes decoded. `nil` when nothing does.
    static func fragment(of address: String) -> String? {
        guard let hash = address.firstIndex(of: "#") else { return nil }
        let fragment = String(address[address.index(after: hash)...])
        return fragment.isEmpty ? nil : fragment.percentDecoded ?? fragment
    }
}
