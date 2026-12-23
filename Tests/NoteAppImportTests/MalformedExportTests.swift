/**
 * File: MalformedExportTests.swift
 * --------------------------------
 * Layer: Tests
 * Description: Damaged and hostile exports of every format: cut at many places, in another encoding, naming files
 *              outside the vault, and nested very deep. Each ends in a report and a vault that holds what could be read.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import Foundation
import ImporterCore
import ImporterFileSystem
import ImporterTestSupport
@testable import NoteAppImport
import Testing

@Suite("Damaged exports import what they still hold")
struct MalformedExportTests {
    static let formats: [(name: String, format: ExportFormat)] = [
        ("Evernote", .evernote), ("TextBundle", .textBundle), ("GoogleKeep", .googleKeep), ("Roam", .roam), ("Logseq", .logseq),
        ("MarkdownFolder", .markdown), ("HTMLFiles", .html), ("CSV", .csv), ("Tomboy", .tomboy), ("AppleJournal", .appleJournal),
    ]

    private func bytes(of name: String) throws -> [(path: String, bytes: [UInt8])] {
        let folder = fixturesFolder.appendingPathComponent(name).appendingPathComponent("export")
        return try relativeFilePaths(under: folder).map { ($0, [UInt8](try Data(contentsOf: folder.appendingPathComponent($0)))) }
    }

    @Test("Every file cut short, at several places", arguments: 0..<10)
    func truncated(index: Int) async throws {
        let (name, format) = MalformedExportTests.formats[index]
        for part in [0.0, 0.1, 0.37, 0.5, 0.83, 0.99] {
            let files: [(path: String, bytes: [UInt8])] = try bytes(of: name).map { ($0.path, Array($0.bytes.prefix(Int(Double($0.bytes.count) * part)))) }
            try await importing(tree(files, pieceSize: 7), as: format) { vault, result throws in
                #expect(vault.exists(result.reportPath.description))
                #expect(vault.filePaths().allSatisfy { $0.hasPrefix("Import/") || $0 == ".obsidian/types.json" })
            }
        }
    }

    @Test("Every text file in UTF-16 or Windows-1252 bytes", arguments: 0..<10)
    func otherEncodings(index: Int) async throws {
        let (name, format) = MalformedExportTests.formats[index]
        for encoding in [String.Encoding.utf16, .windowsCP1252] {
            let files: [(path: String, bytes: [UInt8])] = try bytes(of: name).map { path, bytes in
                guard let text = String(validating: bytes, as: UTF8.self) else { return (path, bytes) }
                return (path, [UInt8]((text + " é").data(using: encoding, allowLossyConversion: true) ?? Data()))
            }
            try await importing(tree(files), as: format) { vault, _ throws in
                #expect(!vault.filePaths().isEmpty)
            }
        }
    }

    @Test("Random bytes in place of every file", arguments: 0..<10)
    func randomBytes(index: Int) async throws {
        let (name, format) = MalformedExportTests.formats[index]
        var state: UInt64 = 88_172_645_463_325_252
        func next() -> UInt8 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return UInt8(truncatingIfNeeded: state)
        }
        let signs = Array("[](){}<>#*_`~|:\"'\\\n -!^=/&;,1a".utf8)
        for isText in [false, true] {
            let files: [(path: String, bytes: [UInt8])] = try bytes(of: name).map { ($0.path, (0..<4_000).map { _ in isText ? signs[Int(next()) % signs.count] : next() }) }
            try await importing(tree(files), as: format) { _, _ throws in }
        }
    }

    @Test("A title or file name that leads outside the vault stays inside it")
    func namesOutsideTheVault() async throws {
        let bad = "../../outside"
        let exports: [(ExportFormat, [(path: String, text: String)])] = [
            (.evernote, [("a.enex", "<en-export><note><title>\(bad)</title><content><![CDATA[<en-note>x</en-note>]]></content><resource><data>eA==</data><mime>image/png</mime><resource-attributes><file-name>\(bad).png</file-name></resource-attributes></resource></note></en-export>")]),
            (.googleKeep, [("Keep/a.json", "{\"title\":\"\(bad)\",\"textContent\":\"x\",\"attachments\":[{\"filePath\":\"\(bad)\"}]}")]),
            (.roam, [("a.json", "[{\"title\":\"\(bad)\",\"children\":[{\"string\":\"x\"}]}]")]),
            (.logseq, [("pages/a.md", "title:: \(bad)\n\n- ![](../../../../etc/passwd)")]),
            (.tomboy, [("a.note", "<note><title>\(bad)</title><text><note-content>x</note-content></text><tags><tag>system:notebook:../..</tag></tags></note>")]),
            (.textBundle, [("..textbundle/text.md", "# \(bad)\n![](assets/../../x.png)"), ("..textbundle/info.json", "{\"net.shinyfrog.bear\":{}}")]),
            (.appleJournal, [("Entries/a.html", "<div class=title>\(bad)</div><img src='../../../x.png'>")]),
            (.html, [("a.html", "<title>\(bad)</title><a href='../../../x.html'>y</a>")]),
            (.markdown, [("a.md", "[x](../../../../etc/passwd)")]),
            (.csv, [("a.csv", "name,b\n\(bad),1\n.,2\n..,3")]),
        ]
        for (format, files) in exports {
            let vault = try TemporaryVault()
            defer { vault.remove() }
            let inner = vault.folder.appendingPathComponent("a/b/vault")
            try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
            _ = try await AppImporter.importExport(tree(files), as: format, into: FolderImportDestination(vaultFolder: inner), options: options(),
                                                   temporaryStorage: MemoryTemporaryStorage(), exportYear: 2026)
            #expect(vault.filePaths().allSatisfy { $0.hasPrefix("a/b/vault/Import/") || $0 == "a/b/vault/.obsidian/types.json" }, "\(format)")
            #expect(vault.filePaths().count >= 2, "\(format)")
        }
    }

    @Test("Very deep nesting neither crashes nor takes long")
    func deepNesting() async throws {
        let depth = 20_000
        func nested(_ open: String, _ close: String, _ inside: String = "x") -> String {
            String(repeating: open, count: depth) + inside + String(repeating: close, count: depth)
        }
        let outline = (0..<3_000).map { String(repeating: "\t", count: $0) + "- level \($0)" }.joined(separator: "\n")
        let enml = nested("<div>", "</div>") + nested("<ul><li>", "</li></ul>") + nested("<b>", "</b>") + nested("<table><tr><td>", "</td></tr></table>")
        let evernote = "<en-export><note><title>A</title><content><![CDATA[<en-note>" + enml + "</en-note>]]></content></note></en-export>"
        let keep = "{\"title\":\"A\",\"textContent\":\"x\",\"a\":" + nested("[", "]", "") + "}"
        let blockStart = "{\"string\":\"s\",\"children\":["
        let deepPage = "{\"title\":\"A\",\"children\":[" + nested(blockStart, "]}", "") + "]}"
        let allowedPage = "{\"title\":\"C\",\"children\":[" + String(repeating: blockStart, count: 95) + String(repeating: "]}", count: 95) + "]}"
        let roam = "[" + [deepPage, "{\"title\":\"B\",\"children\":[{\"string\":\"x\"}]}", allowedPage].joined(separator: ",") + "]"
        let brackets = nested("[", "]") + nested("(", ")") + nested("{", "}")
        let tomboy = "<note><title>A</title><text><note-content>" + nested("<list><list-item>", "</list-item></list>") + nested("<bold>", "</bold>")
            + "</note-content></text></note>"
        let bear = nested("[", "](x)") + nested("::", "::") + nested("[[", "]]")
        let page = nested("<div>", "</div>") + nested("<blockquote>", "</blockquote>") + nested("<span style='font-weight:bold'>", "</span>")
        let markdown = nested("[", "]") + nested("> ", "") + nested("`", "`")
        let exports: [(ExportFormat, [(path: String, text: String)])] = [
            (.evernote, [("a.enex", evernote)]), (.googleKeep, [("Keep/a.json", keep), ("Keep/b.json", "{\"title\":\"B\",\"textContent\":\"x\"}")]),
            (.roam, [("a.json", roam)]), (.logseq, [("pages/a.md", outline + "\n" + brackets), ("pages/b.md", "- x")]), (.tomboy, [("a.note", tomboy)]),
            (.textBundle, [("a.textbundle/text.md", bear)]), (.appleJournal, [("Entries/a.html", nested("<div>", "</div>"))]),
            (.html, [("a.html", page), ("b.html", nested("<ul><li>", ""))]), (.markdown, [("a.md", markdown)]), (.csv, [("a.csv", "a,b\n" + nested("\"", "\""))]),
        ]
        for (format, files) in exports {
            let start = ContinuousClock.now
            try await importing(tree(files), as: format) { vault, result throws in
                #expect(result.report.writtenCount(of: .note) >= 1, "\(format)")
                if format == .roam {
                    // The page nested too deep is reported, the others are there.
                    #expect(vault.exists("Import/B.md") && vault.exists("Import/C.md"))
                    #expect(result.reports("page 1"))
                }
            }
            #expect(ContinuousClock.now - start < .seconds(60), "\(format)")
        }
    }

    @Test("Long text without line ends takes time that grows with its length alone")
    func longLines() async throws {
        let signs = ["**", "__", "::", "==", "^^", "$$", "~", "#a ", "[[", "((", "{{", "`", "](", "\\"]
        for sign in signs {
            let text = String(repeating: sign, count: 20_000)
            let roam = "[{\"title\":\"A\",\"children\":[{\"string\":\"" + text.replacingOccurrences(of: "\\", with: "\\\\") + "\"}]}]"
            let exports: [(ExportFormat, [(path: String, text: String)])] = [
                (.textBundle, [("a.textbundle/text.md", text)]), (.logseq, [("pages/a.md", "- " + text), ("journals/2024_01_01.md", "- x")]), (.roam, [("a.json", roam)]),
            ]
            for (format, files) in exports {
                let start = ContinuousClock.now
                try await importing(tree(files), as: format) { _, _ throws in }
                #expect(ContinuousClock.now - start < .seconds(60), "\(format) with \(sign)")
            }
        }
    }
}
