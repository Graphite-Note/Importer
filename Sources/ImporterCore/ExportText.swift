/**
 * File: ExportText.swift
 * ----------------------
 * Layer: Core
 * Description: The text of an export's file from its bytes: UTF-8, UTF-16 by its byte order mark, and Western European
 *              (Windows-1252) for bytes that are neither, with the encoding found told, so that a report can say it.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

/// The text of a file of an export.
public struct ExportText: Equatable, Sendable {
    /// How the file's bytes were read.
    public enum Encoding: Equatable, Sendable {
        case utf8
        case utf16
        /// Bytes that are no UTF-8, read as Windows-1252, the encoding older Western European files have. Text in
        /// another old encoding reads wrong, which the report should say.
        case windows1252
    }

    /// The text, its lines ended by `\n` whatever ended them in the file, without a byte order mark.
    public let text: String
    public let encoding: Encoding

    /// The text of `bytes`.
    public init(_ bytes: [UInt8]) {
        var decoded: String
        if bytes.count >= 2, (bytes[0] == 0xFF && bytes[1] == 0xFE) || (bytes[0] == 0xFE && bytes[1] == 0xFF) {
            let isLittleEndian = bytes[0] == 0xFF
            var units: [UInt16] = []
            units.reserveCapacity(bytes.count / 2)
            var index = 2
            while index + 1 < bytes.count {
                let first = UInt16(bytes[index]), second = UInt16(bytes[index + 1])
                units.append(isLittleEndian ? first | second << 8 : first << 8 | second)
                index += 2
            }
            decoded = String(decoding: units, as: UTF16.self)
            encoding = .utf16
        } else if let text = String(validating: bytes, as: UTF8.self) {
            decoded = text
            encoding = .utf8
        } else {
            decoded = String(String.UnicodeScalarView(bytes.map { byte in
                (0x80...0x9F).contains(byte) ? ExportText.windows1252[Int(byte) - 0x80] : Unicode.Scalar(byte)
            }))
            encoding = .windows1252
        }
        if decoded.unicodeScalars.first == "\u{FEFF}" { decoded.unicodeScalars.removeFirst() }
        text = ExportText.withLineFeeds(decoded)
    }

    /// `text` with every line ended by `\n`.
    public static func withLineFeeds(_ text: String) -> String {
        guard text.utf8.contains(0x0D) else { return text }
        return text.replacingEvery("\r\n", with: "\n").replacingEvery("\r", with: "\n")
    }

    /// What a report says of a file read as Windows-1252, `nil` for one read in its own encoding.
    public var finding: String? {
        encoding == .windows1252
            ? "the file is not UTF-8 and was read as Western European (Windows-1252): letters may be wrong if it had another encoding" : nil
    }

    /// The characters of the bytes 0x80 to 0x9F, the five bytes Windows-1252 leaves undefined as the character that
    /// stands for an unreadable one.
    private static let windows1252: [Unicode.Scalar] = Array(
        "€\u{FFFD}‚ƒ„…†‡ˆ‰Š‹Œ\u{FFFD}Ž\u{FFFD}\u{FFFD}‘’“”•–—˜™š›œ\u{FFFD}žŸ".unicodeScalars)
}
