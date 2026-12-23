/**
 * File: Base64Decoder.swift
 * -------------------------
 * Layer: Core
 * Description: Base64 text decoded piece by piece, so that a file held inside an export's text is written out without
 *              being held whole, and the file name extensions of media types.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

/// Base64 decoded piece by piece. The URL-safe alphabet, spaces and line breaks are allowed.
public struct Base64Decoder: Sendable {
    private var buffer: UInt32 = 0
    private var bitCount = 0
    private var hasEnded = false
    /// Whether a byte that is no base64 was met: what was decoded cannot be trusted.
    public private(set) var hasInvalidBytes = false

    public init() {}

    /// The bytes that `text`, the next piece of base64, completes.
    public mutating func decode(_ text: some Sequence<UInt8>) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.underestimatedCount / 4 * 3 + 3)
        for unit in text {
            let value: UInt32
            switch unit {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"): value = UInt32(unit - UInt8(ascii: "A"))
            case UInt8(ascii: "a")...UInt8(ascii: "z"): value = UInt32(unit - UInt8(ascii: "a")) + 26
            case UInt8(ascii: "0")...UInt8(ascii: "9"): value = UInt32(unit - UInt8(ascii: "0")) + 52
            case UInt8(ascii: "+"), UInt8(ascii: "-"): value = 62
            case UInt8(ascii: "/"), UInt8(ascii: "_"): value = 63
            case UInt8(ascii: "="):
                hasEnded = true
                continue
            case UInt8(ascii: " "), UInt8(ascii: "\n"), UInt8(ascii: "\r"), UInt8(ascii: "\t"): continue
            default:
                hasInvalidBytes = true
                continue
            }
            if hasEnded { continue }
            buffer = (buffer & 0xFFFF) << 6 | value
            bitCount += 6
            if bitCount >= 8 {
                bitCount -= 8
                bytes.append(UInt8((buffer >> UInt32(bitCount)) & 0xFF))
            }
        }
        return bytes
    }

    /// The bytes of `text`, `nil` when it is not base64.
    public static func decoded(_ text: String) -> [UInt8]? {
        var decoder = Base64Decoder()
        let bytes = decoder.decode(text.utf8)
        return decoder.hasInvalidBytes ? nil : bytes
    }
}

/// Media types (`image/png`) and the files they stand for.
public enum MediaType {
    /// The extension a file of `mediaType` is named with, `bin` for a type without a usual one.
    public static func pathExtension(of mediaType: String) -> String {
        let known: [String: String] = [
            "image/png": "png", "image/jpeg": "jpg", "image/jpg": "jpg", "image/gif": "gif", "image/webp": "webp",
            "image/svg+xml": "svg", "image/bmp": "bmp", "image/avif": "avif", "image/heic": "heic", "image/tiff": "tiff",
            "application/pdf": "pdf", "text/plain": "txt", "text/html": "html", "text/csv": "csv",
            "audio/mpeg": "mp3", "audio/wav": "wav", "audio/x-wav": "wav", "audio/amr": "amr", "audio/mp4": "m4a",
            "audio/x-m4a": "m4a", "audio/3gpp": "3gp", "video/mp4": "mp4", "video/webm": "webm", "video/quicktime": "mov",
            "application/zip": "zip", "application/msword": "doc", "application/vnd.ms-excel": "xls",
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document": "docx",
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": "xlsx",
            "application/vnd.openxmlformats-officedocument.presentationml.presentation": "pptx",
        ]
        if let known = known[mediaType.lowercased()] { return known }
        let subtype = mediaType.split(separator: "/").last.map(String.init) ?? ""
        return !subtype.isEmpty && subtype.count <= 5 && subtype.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) ? subtype : "bin"
    }

    /// The type and bytes of a `data:` address (`data:image/png;base64,iVBOR…`), `nil` when it holds nothing readable.
    public static func contents(ofDataAddress address: String) -> (mediaType: String, bytes: [UInt8])? {
        guard address.prefix(5).lowercased() == "data:", let comma = address.firstIndex(of: ",") else { return nil }
        let header = address[address.index(address.startIndex, offsetBy: 5)..<comma].lowercased()
        let payload = String(address[address.index(after: comma)...])
        let mediaType = header.split(separator: ";").first.map { String($0).trimmingSpaces() } ?? ""
        let bytes: [UInt8]? = header.hasSuffix(";base64") ? Base64Decoder.decoded(payload) : Array((payload.percentDecoded ?? payload).utf8)
        guard let bytes, !bytes.isEmpty else { return nil }
        return (mediaType.isEmpty ? "text/plain" : mediaType, bytes)
    }
}
