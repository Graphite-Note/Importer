/**
 * File: ExportReadingTests.swift
 * ------------------------------
 * Layer: Tests
 * Description: The parts of the core that read exports: checksums, base64, encodings, dates, XML and JSON in pieces,
 *              HTML that is nested deep or left open, tables, and files picked together.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import Foundation
@testable import ImporterCore
import ImporterFileSystem
import ImporterTestSupport
import Testing

private struct Pieces: ExportFileReading {
    var pieces: [[UInt8]]

    init(_ text: String, size: Int) {
        let bytes = Array(text.utf8)
        pieces = stride(from: 0, to: bytes.count, by: size).map { Array(bytes[$0..<min(bytes.count, $0 + size)]) }
    }

    mutating func read() async throws -> [UInt8]? {
        pieces.isEmpty ? nil : pieces.removeFirst()
    }
}

@Suite("Reading exports")
struct ExportReadingTests {
    @Test("MD5 of RFC 1321's own examples, given whole and in pieces", arguments: [
        ("", "d41d8cd98f00b204e9800998ecf8427e"), ("a", "0cc175b9c0f1b6a831c399e269772661"), ("abc", "900150983cd24fb0d6963f7d28e17f72"),
        ("message digest", "f96b697d7cb7938d525a2f31aaf161d0"), ("abcdefghijklmnopqrstuvwxyz", "c3fcd3d76192e4007dfb496cca67e13b"),
        ("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789", "d174ab98d277d9f5a5611c2c9f419d9f"),
        ("12345678901234567890123456789012345678901234567890123456789012345678901234567890", "57edf4a22be3c955ac49da2e2107b67a"),
    ])
    func checksum(text: String, expected: String) {
        #expect(MD5.hexadecimal(of: Array(text.utf8)) == expected)
        for size in [1, 3, 63, 64, 65] {
            var checksum = MD5()
            let bytes = Array(text.utf8)
            for start in stride(from: 0, to: bytes.count, by: size) { checksum.update(with: Array(bytes[start..<min(bytes.count, start + size)])) }
            #expect(checksum.hexadecimal == expected)
        }
    }

    @Test("Base64 in pieces, with line ends, without padding and damaged")
    func base64() {
        for count in 0..<70 {
            let bytes = (0..<count).map { UInt8(truncatingIfNeeded: $0 * 37) }
            let text = Data(bytes).base64EncodedString(options: .lineLength64Characters)
            #expect(Base64Decoder.decoded(text) == bytes)
            #expect(Base64Decoder.decoded(text.replacingOccurrences(of: "=", with: "")) == bytes)
            var decoder = Base64Decoder()
            var pieces: [UInt8] = []
            for byte in text.utf8 { pieces += decoder.decode([byte]) }
            #expect(pieces == bytes)
        }
        #expect(Base64Decoder.decoded("ab!d") == nil)
        #expect(MediaType.contents(ofDataAddress: "data:image/png;base64,AAEC")?.bytes == [0, 1, 2])
        #expect(MediaType.contents(ofDataAddress: "data:,a%20b")?.bytes == Array("a b".utf8))
        #expect(MediaType.contents(ofDataAddress: "data:image/png;base64,!!")?.mediaType == nil)
        #expect(MediaType.pathExtension(of: "image/jpeg") == "jpg")
        #expect(MediaType.pathExtension(of: "../x") == "x")
        #expect(MediaType.pathExtension(of: "a/b.c/..") == "bin")
    }

    @Test("Text in UTF-8, UTF-16 and Windows-1252, its line ends and byte order mark")
    func encodings() {
        #expect(ExportText([0xEF, 0xBB, 0xBF] + Array("a\r\nb\rc".utf8)).text == "a\nb\nc")
        #expect(ExportText([0xFF, 0xFE, 0x61, 0, 0xE9, 0]) .text == "aé")
        #expect(ExportText([0xFE, 0xFF, 0, 0x61, 0, 0xE9]).text == "aé")
        let western = ExportText([0x61, 0x80, 0x81, 0xE9])
        #expect(western.text == "a€\u{FFFD}é")
        #expect(western.encoding == .windows1252 && western.finding != nil)
        #expect(ExportText([]).text.isEmpty)
    }

    @Test("Dates from seconds and from ISO 8601")
    func dates() {
        #expect(CivilDateTime(secondsSince1970: 0)?.dateTimeText == "1970-01-01T00:00:00")
        #expect(CivilDateTime(secondsSince1970: 1_709_164_800)?.dateTimeText == "2024-02-29T00:00:00")
        #expect(CivilDateTime(secondsSince1970: -1)?.dateTimeText == "1969-12-31T23:59:59")
        #expect(CivilDateTime(secondsSince1970: .max) == nil)
        for seconds in stride(from: Int64(-60_000_000_000), through: 250_000_000_000, by: 977_777_777) {
            #expect(CivilDateTime(secondsSince1970: seconds)?.secondsSince1970 == seconds)
        }
        #expect(CivilDateTime(year: 2023, month: 2, day: 29) == nil)
        #expect(CivilDateTime.reading(iso8601: "20240305T081500Z")?.secondsSince1970 == 1_709_626_500)
        #expect(CivilDateTime.reading(iso8601: "2010-05-02T10:30:00.1234567+02:00")?.secondsSince1970 == 1_272_789_000)
        #expect(CivilDateTime.reading(iso8601: "2024-03-05")?.hasTime == false)
        for text in ["", "2024", "2024-3-5", "2024-13-01", "20240305T0815xx", "2024-03-05 x", "+024-03-05"] {
            #expect(CivilDateTime.reading(iso8601: text) == nil, "\(text)")
        }
    }

    @Test("XML gives the same events however its pieces are cut", arguments: [1, 2, 3, 5, 1_000])
    func xml(size: Int) async throws {
        let text = "\u{FEFF}<?xml version=\"1.0\"?><!DOCTYPE a [<!ENTITY x \"y\">]><!-- <b> --><a k=\"1 &amp; 2\" l='>'>x &lt;é&#233;<![CDATA[<c> ]] &amp;]]><d/></a>"
        var reader = XMLEventReader(Pieces(text, size: size))
        var written = ""
        var content: [UInt8] = []
        while let event = try await reader.next() {
            switch event {
            case .start(let name, let attributes): written += "<\(name)\(attributes.sorted { $0.key < $1.key }.map { " \($0.key)=\($0.value)" }.joined())>"
            case .end(let name): written += "</\(name)>"
            case .text(let bytes): content += bytes
            }
        }
        #expect(written == "<a k=1 & 2 l=>><d></d></a>")
        #expect(String(decoding: content, as: UTF8.self) == "x <éé<c> ]] &amp;")
        #expect(!reader.isCutShort)
        var cut = XMLEventReader(Pieces("<a>x<b k=\"1", size: size))
        while try await cut.next() != nil {}
        #expect(cut.isCutShort)
    }

    @Test("The elements of a JSON array one by one", arguments: [1, 2, 7, 1_000])
    func jsonElements(size: Int) async throws {
        func elements(_ text: String) async throws -> (texts: [String], isCutShort: Bool) {
            var reader = JSONElementReader(Pieces(text, size: size))
            var texts: [String] = []
            while let bytes = try await reader.next() { texts.append(String(decoding: bytes, as: UTF8.self)) }
            return (texts, reader.isCutShort)
        }
        let whole = try await elements("\u{FEFF} [ {\"a\":\"]}\\\"\"} , 12,\"x,\\\\\",[1,[2]], null ] trailing")
        #expect(whole.texts == ["{\"a\":\"]}\\\"\"}", "12", "\"x,\\\\\"", "[1,[2]]", "null"])
        #expect(!whole.isCutShort)
        #expect(try await elements("{\"a\":[1]}").texts == ["{\"a\":[1]}"])
        let cut = try await elements("[{\"a\":1},{\"b\":")
        #expect(cut.texts == ["{\"a\":1}"] && cut.isCutShort)
        await #expect(throws: JSONElementReaderError.notJSON) { try await elements("<html>") }
        var large = JSONElementReader(Pieces("[\"aaaaaaaaaa\"]", size: size), maximumElementSize: 5)
        await #expect(throws: JSONElementReaderError.elementTooLarge) { try await large.next() }
    }

    @Test("HTML nested deeper than the limit keeps its text in order, and elements left open end where the next starts")
    func html() {
        let deep = HTMLDocument(String(repeating: "<div>", count: 50_000) + "in" + String(repeating: "</div>", count: 50_000) + "<p>after</p>", maximumDepth: 40)
        #expect(deep.root.textContent == "inafter")
        #expect(deep.root.children.last?.tagName == "p")
        let open = HTMLDocument("<ul><li>One<li>Two</ul><p>a<p>b<table><tr><td>1<td>2<tr><td>3</table>", closesImpliedElements: true)
        #expect(open.root.descendants(where: { $0.tagName == "li" }).map(\.textContent) == ["One", "Two"])
        #expect(open.root.descendants(where: { $0.tagName == "p" }).first?.textContent == "a")
        #expect(open.root.descendants(where: { $0.tagName == "tr" }).map(\.textContent) == ["12", "3"])
    }

    @Test("Tables with other separators, and one that is cut short")
    func tables() {
        #expect(CSVTable.separator(of: "a;b;\"c,d,e,f\"\n1,2,3,4") == ";")
        #expect(CSVTable.separator(of: "a\tb\n") == "\t")
        #expect(CSVTable.separator(of: "abc") == ",")
        #expect(CSVTable("a;b\n1,5;x", separator: ";").rows == [["1,5", "x"]])
        #expect(CSVTable("a,b\n1,\"x").endsInsideQuotes)
        #expect(!CSVTable("a,b\n1,\"x\"").endsInsideQuotes)
    }

    @Test("Picked files are read by what they are, and packed notes inside them are opened")
    func pickedFiles() async throws {
        let pack = ZipBuilder(entries: [.stored("text.md", text: "x"), .stored("info.json", text: "{}")]).data
        let backup = ZipBuilder(entries: [.stored("One.textbundle/text.md", text: "1"), .stored("Two.textpack", pack), .stored("Bad.textpack", text: "no zip")]).data
        let sources: [any RandomAccessSource] = [MemoryRandomAccessSource([UInt8](backup)), MemoryRandomAccessSource([UInt8](pack)), MemoryRandomAccessSource(Array("<x>".utf8))]
        let picked = try await ExportFileTree.reading(pickedFiles: sources, named: ["All.bear2bk", "Three.textpack", "a.enex"], temporaryStorage: MemoryTemporaryStorage())
        #expect(picked.files.map(\.path) == ["One.textbundle/text.md", "Two.textpack", "Bad.textpack", "Three.textbundle/text.md", "Three.textbundle/info.json", "a.enex"])
        let opened = await picked.openingPackedNotes(temporaryStorage: MemoryTemporaryStorage())
        #expect(opened.files.map(\.path).contains("Two.textbundle/text.md"))
        #expect(opened.skippedEntries.count == 1)
        #expect(try await opened.files.last?.contents() == Array("<x>".utf8))
    }
}
