/**
 * File: XMLEventReader.swift
 * --------------------------
 * Layer: Core
 * Description: Reads an XML file as a run of tags and pieces of text, never whole, so that an export of gigabytes with
 *              its attachments inside costs the memory of one piece. A file cut short gives what it holds and says so.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

/// One event of an XML file read in order.
public enum XMLEvent: Equatable, Sendable {
    /// An element's start, its name and attributes as written. A self-closed element gives its end right after.
    case start(name: String, attributes: [String: String])
    /// An element's end.
    case end(name: String)
    /// Text, or a piece of it: its bytes, character references decoded outside CDATA sections. A long text comes in
    /// several pieces, cut anywhere, a character of several bytes included.
    case text([UInt8])
}

/// Why an XML file could not be read further.
public enum XMLEventReaderError: Error, Equatable, Sendable, CustomStringConvertible {
    /// A tag longer than any real one: the file is no XML, or damaged.
    case tagTooLong
    /// The file is written in UTF-16, which is not read piece by piece.
    case unsupportedEncoding

    public var description: String {
        switch self {
        case .tagTooLong: return "it is damaged, or no XML file: a tag has no end"
        case .unsupportedEncoding: return "it is written in UTF-16, and only UTF-8 is read"
        }
    }
}

/// An XML file read event by event. It checks no document type and no nesting: an importer reads the elements it knows
/// and leaves the rest.
public struct XMLEventReader {
    private var source: any ExportFileReading
    private var buffer: [UInt8] = []
    private var position = 0
    private var isAtEnd = false
    private var hasStarted = false
    private var isInCDATA = false
    private var pendingEnd: String?
    /// Whether the file ended inside a tag, a comment or a CDATA section.
    public private(set) var isCutShort = false

    /// The most bytes one tag may take.
    static let maximumTagSize = 1_048_576

    public init(_ source: any ExportFileReading) {
        self.source = source
    }

    /// The next event, `nil` at the end of the file.
    public mutating func next() async throws -> XMLEvent? {
        if let name = pendingEnd {
            pendingEnd = nil
            return .end(name: name)
        }
        if !hasStarted {
            hasStarted = true
            try await fill(atLeast: 3)
            if buffer.starts(with: [0xEF, 0xBB, 0xBF]) { position = 3 }
            if buffer.starts(with: [0xFF, 0xFE]) || buffer.starts(with: [0xFE, 0xFF]) { throw XMLEventReaderError.unsupportedEncoding }
        }
        while true {
            if isInCDATA {
                if let text = try await readCDATA() { return .text(text) }
                continue
            }
            try await fill(atLeast: 1)
            guard position < buffer.count else { return nil }
            guard buffer[position] == UInt8(ascii: "<") else {
                if let text = try await readText() { return .text(text) }
                continue
            }
            try await fill(atLeast: 9)
            if starts(with: "<![CDATA[") {
                position += 9
                isInCDATA = true
            } else if starts(with: "<!--") {
                position += 4
                try await skip(past: Array("-->".utf8))
            } else if starts(with: "<?") {
                position += 2
                try await skip(past: Array("?>".utf8))
            } else if starts(with: "<!") {
                try await skipDeclaration()
            } else if let event = try await readTag() {
                return event
            }
        }
    }

    // MARK: Bytes

    /// Reads on until `count` bytes are ahead or the file ends.
    private mutating func fill(atLeast count: Int) async throws {
        while buffer.count - position < count, !isAtEnd {
            guard let piece = try await source.read() else {
                isAtEnd = true
                return
            }
            if position == buffer.count {
                buffer = piece
            } else {
                buffer.removeFirst(position)
                buffer.append(contentsOf: piece)
            }
            position = 0
        }
    }

    private func starts(with text: StaticString) -> Bool {
        let count = text.utf8CodeUnitCount
        guard position + count <= buffer.count else { return false }
        return text.withUTF8Buffer { expected in
            for offset in 0..<count where buffer[position + offset] != expected[offset] { return false }
            return true
        }
    }

    private func firstOffset(of needle: [UInt8]) -> Int? {
        buffer.withUnsafeBufferPointer { TextBytes.firstOffset(of: needle, in: $0, from: position, to: buffer.count) }
    }

    /// Skips up to the end of `terminator`, holding no more than a piece.
    private mutating func skip(past terminator: [UInt8]) async throws {
        while true {
            if let found = firstOffset(of: terminator) {
                position = found + terminator.count
                return
            }
            position = max(position, buffer.count - terminator.count + 1)
            let available = buffer.count - position
            try await fill(atLeast: available + 1)
            if isAtEnd, buffer.count - position == available {
                position = buffer.count
                isCutShort = true
                return
            }
        }
    }

    /// Skips a document type declaration, with the declarations it may hold between brackets.
    private mutating func skipDeclaration() async throws {
        var bracketDepth = 0
        while true {
            try await fill(atLeast: 1)
            guard position < buffer.count else {
                isCutShort = true
                return
            }
            let byte = buffer[position]
            position += 1
            if byte == UInt8(ascii: "[") { bracketDepth += 1 }
            if byte == UInt8(ascii: "]") { bracketDepth -= 1 }
            if byte == UInt8(ascii: ">"), bracketDepth <= 0 { return }
        }
    }

    // MARK: Text

    private mutating func readCDATA() async throws -> [UInt8]? {
        try await fill(atLeast: 3)
        if let end = firstOffset(of: Array("]]>".utf8)) {
            let text = Array(buffer[position..<end])
            position = end + 3
            isInCDATA = false
            return text.isEmpty ? nil : text
        }
        // The last two bytes may start the section's end.
        let end = isAtEnd ? buffer.count : buffer.count - 2
        if isAtEnd {
            isInCDATA = false
            isCutShort = true
        }
        let text = Array(buffer[position..<max(position, end)])
        position = max(position, end)
        if text.isEmpty, !isAtEnd { try await fill(atLeast: buffer.count - position + 1) }
        return text.isEmpty ? nil : text
    }

    private mutating func readText() async throws -> [UInt8]? {
        var end = position
        while end < buffer.count, buffer[end] != UInt8(ascii: "<") { end += 1 }
        // A character reference cut by the piece's end is kept for the next piece.
        if end == buffer.count, !isAtEnd,
            let ampersand = buffer[max(position, end - 32)..<end].lastIndex(of: UInt8(ascii: "&")),
            !buffer[ampersand..<end].contains(UInt8(ascii: ";"))
        {
            if ampersand == position {
                try await fill(atLeast: buffer.count - position + 1)
                return nil
            }
            end = ampersand
        }
        let raw = buffer[position..<end]
        position = end
        return raw.contains(UInt8(ascii: "&")) ? XMLEventReader.decodingReferences(in: raw) : Array(raw)
    }

    private static func decodingReferences(in bytes: ArraySlice<UInt8>) -> [UInt8] {
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count)
        var index = bytes.startIndex
        while index < bytes.endIndex {
            if bytes[index] == UInt8(ascii: "&"),
                let end = bytes[index..<min(index + 32, bytes.endIndex)].firstIndex(of: UInt8(ascii: ";"))
            {
                result.append(contentsOf: HTMLCharacterReferences.decode(String(decoding: bytes[index...end], as: UTF8.self)).utf8)
                index = end + 1
            } else {
                result.append(bytes[index])
                index += 1
            }
        }
        return result
    }

    // MARK: Tags

    private mutating func readTag() async throws -> XMLEvent? {
        // The tag's end, outside its quoted attribute values.
        var offset = 1
        var quote: UInt8?
        while true {
            if position + offset >= buffer.count {
                guard offset <= XMLEventReader.maximumTagSize else { throw XMLEventReaderError.tagTooLong }
                try await fill(atLeast: offset + 1)
                if position + offset >= buffer.count {
                    position = buffer.count
                    isCutShort = true
                    return nil
                }
            }
            let byte = buffer[position + offset]
            if let open = quote {
                if byte == open { quote = nil }
            } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                quote = byte
            } else if byte == UInt8(ascii: ">") {
                break
            }
            offset += 1
        }
        var inside = buffer[(position + 1)..<(position + offset)]
        position += offset + 1
        if inside.first == UInt8(ascii: "/") {
            let name = String(decoding: inside.dropFirst(), as: UTF8.self).trimmingSpacesAndLineBreaks()
            return .end(name: name)
        }
        let isSelfClosed = inside.last == UInt8(ascii: "/")
        if isSelfClosed { inside = inside.dropLast() }
        let isSpace: (UInt8) -> Bool = { $0 == 0x20 || (0x09...0x0D).contains($0) }
        let nameEnd = inside.firstIndex(where: isSpace) ?? inside.endIndex
        let name = String(decoding: inside[inside.startIndex..<nameEnd], as: UTF8.self)
        var attributes: [String: String] = [:]
        var index = nameEnd
        while index < inside.endIndex {
            while index < inside.endIndex, isSpace(inside[index]) { index += 1 }
            guard let equals = inside[index...].firstIndex(of: UInt8(ascii: "=")) else { break }
            let key = String(decoding: inside[index..<equals], as: UTF8.self).trimmingSpacesAndLineBreaks()
            index = equals + 1
            while index < inside.endIndex, isSpace(inside[index]) { index += 1 }
            guard index < inside.endIndex, inside[index] == UInt8(ascii: "\"") || inside[index] == UInt8(ascii: "'"),
                let close = inside[(index + 1)...].firstIndex(of: inside[index])
            else { break }
            attributes[key] = HTMLCharacterReferences.decode(String(decoding: inside[(index + 1)..<close], as: UTF8.self))
            index = close + 1
        }
        if isSelfClosed { pendingEnd = name }
        return .start(name: name, attributes: attributes)
    }
}
