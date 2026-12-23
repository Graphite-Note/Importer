/**
 * File: GzipDecoder.swift
 * -----------------------
 * Layer: Note apps
 * Description: Decodes gzip (RFC 1952) held in memory, up to a size the caller sets, with the DEFLATE decoder the zip
 *              reader uses.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore

enum GzipDecoder {
    /// Whether `bytes` start as gzip does.
    static func isGzip(_ bytes: [UInt8]) -> Bool {
        bytes.count >= 2 && bytes[0] == 0x1F && bytes[1] == 0x8B
    }

    /// The bytes `compressed` holds, checked against the size and checksum at its end. Refused when they are more than
    /// `maximumSize`, before they are all decoded.
    static func decode(_ compressed: [UInt8], maximumSize: Int) throws -> [UInt8] {
        guard compressed.count >= 18, isGzip(compressed), compressed[2] == 8 else { throw ReportedError("it is not compressed as gzip") }
        let flags = compressed[3]
        let end = compressed.count - 8
        var position = 10
        if flags & 4 != 0 {
            position += 2 + (Int(compressed[10]) | Int(compressed[11]) << 8)
        }
        // A file name and a comment, each ending with a zero.
        for flag: UInt8 in [8, 16] where flags & flag != 0 {
            while position < end, compressed[position] != 0 { position += 1 }
            position += 1
        }
        if flags & 2 != 0 { position += 2 }
        guard position < end else { throw ReportedError("its compressed data is cut short") }
        var inflater = Inflater()
        inflater.append(compressed[position..<end])
        var decoded: [UInt8] = []
        while !inflater.isFinished {
            decoded.append(contentsOf: try inflater.inflate(isInputComplete: true))
            guard decoded.count <= maximumSize else { throw ReportedError("it is larger than \(maximumSize / 1_048_576) MB once decompressed") }
        }
        func number(at offset: Int) -> UInt32 {
            UInt32(compressed[offset]) | UInt32(compressed[offset + 1]) << 8 | UInt32(compressed[offset + 2]) << 16 | UInt32(compressed[offset + 3]) << 24
        }
        guard number(at: end) == CRC32.checksum(of: decoded), number(at: end + 4) == UInt32(truncatingIfNeeded: decoded.count) else {
            throw ReportedError("its compressed data is damaged")
        }
        return decoded
    }
}
