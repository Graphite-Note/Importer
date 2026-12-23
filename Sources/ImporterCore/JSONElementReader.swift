/**
 * File: JSONElementReader.swift
 * -----------------------------
 * Layer: Core
 * Description: Reads the elements of a JSON file's array one after the other, never the whole file, so that an export of
 *              all of a person's pages costs the memory of its largest page and a damaged page costs that page alone.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

/// Why a JSON file could not be read element by element.
public enum JSONElementReaderError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The file starts with neither an array nor an object.
    case notJSON
    /// An element is larger than an importer holds in memory.
    case elementTooLarge

    public var description: String {
        switch self {
        case .notJSON: return "it is no JSON file"
        case .elementTooLarge: return "one of its elements is too large to read"
        }
    }
}

/// The elements of the array a JSON file holds, each given as its bytes, to be read with `JSONValue.parse`. A file that
/// holds an object instead gives that object as its one element.
public struct JSONElementReader {
    private var source: any ExportFileReading
    private var piece: [UInt8] = []
    private var position = 0
    private var isOpen = false
    private var isSingleObject = false
    private var isDone = false
    private let maximumElementSize: Int
    /// Whether the file ended before its array did: what was given is what it still held whole.
    public private(set) var isCutShort = false

    public init(_ source: any ExportFileReading, maximumElementSize: Int = 128 * 1_048_576) {
        self.source = source
        self.maximumElementSize = maximumElementSize
    }

    private mutating func nextByte() async throws -> UInt8? {
        while position >= piece.count {
            guard let next = try await source.read() else { return nil }
            piece = next
            position = 0
        }
        position += 1
        return piece[position - 1]
    }

    /// The next element's bytes, `nil` after the last one.
    public mutating func next() async throws -> [UInt8]? {
        guard !isDone else { return nil }
        var element: [UInt8] = []
        var depth = 0
        var isInString = false
        var isEscaped = false
        while let byte = try await nextByte() {
            if !isOpen {
                switch byte {
                case 0x20, 0x09, 0x0A, 0x0D, 0xEF, 0xBB, 0xBF: continue
                case UInt8(ascii: "["):
                    isOpen = true
                    continue
                case UInt8(ascii: "{"):
                    isOpen = true
                    isSingleObject = true
                default: throw JSONElementReaderError.notJSON
                }
            }
            if element.isEmpty {
                switch byte {
                case 0x20, 0x09, 0x0A, 0x0D, UInt8(ascii: ","): continue
                case UInt8(ascii: "]"):
                    isDone = true
                    return nil
                default: break
                }
            }
            if isInString {
                element.append(byte)
                if isEscaped {
                    isEscaped = false
                } else if byte == UInt8(ascii: "\\") {
                    isEscaped = true
                } else if byte == UInt8(ascii: "\"") {
                    isInString = false
                    if depth == 0 { return element }
                }
            } else {
                switch byte {
                case UInt8(ascii: "\""): isInString = true
                case UInt8(ascii: "["), UInt8(ascii: "{"): depth += 1
                case UInt8(ascii: "]"), UInt8(ascii: "}"):
                    if depth == 0 {
                        // The array's own end, right after a number or a word.
                        isDone = true
                        return element
                    }
                    depth -= 1
                    if depth == 0 {
                        element.append(byte)
                        if isSingleObject { isDone = true }
                        return element
                    }
                case UInt8(ascii: ","), 0x20, 0x09, 0x0A, 0x0D:
                    if depth == 0 { return element }
                default: break
                }
                element.append(byte)
            }
            guard element.count <= maximumElementSize else { throw JSONElementReaderError.elementTooLarge }
        }
        isDone = true
        isCutShort = true
        return nil
    }
}
