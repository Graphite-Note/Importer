/**
 * File: ProtobufMessage.swift
 * ---------------------------
 * Layer: Note apps
 * Description: Reads the fields of a Protocol Buffers message one after the other, from its published wire format, with
 *              no schema: numbers, texts and the messages inside it, none read past its end.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore

/// The bytes of one message. The messages inside it are parts of the same bytes, never copied.
struct ProtobufMessage: Sendable {
    let bytes: ArraySlice<UInt8>

    init(_ bytes: ArraySlice<UInt8>) {
        self.bytes = bytes
    }

    init(_ bytes: [UInt8]) {
        self.bytes = bytes[...]
    }

    /// One field: its number and what it holds.
    struct Field {
        var number: Int
        var value: Value

        /// A whole number, 0 for another kind of value. Negative numbers are written as their 64 bits.
        var integer: Int {
            guard case .number(let number) = value else { return 0 }
            return Int(truncatingIfNeeded: Int64(bitPattern: number))
        }

        /// A number of 32 bits with a fraction, `nil` for another kind of value.
        var float: Float? {
            guard case .fixed32(let pattern) = value else { return nil }
            return Float(bitPattern: pattern)
        }

        /// The message inside, `nil` for another kind of value.
        var message: ProtobufMessage? {
            guard case .bytes(let bytes) = value else { return nil }
            return ProtobufMessage(bytes)
        }

        /// The text, `nil` for another kind of value.
        var text: String? {
            guard case .bytes(let bytes) = value else { return nil }
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    enum Value {
        case number(UInt64)
        case fixed32(UInt32)
        case fixed64(UInt64)
        case bytes(ArraySlice<UInt8>)
    }

    /// The fields in their order.
    var fields: FieldReader {
        FieldReader(bytes: bytes)
    }

    /// The last field of `number`, the one that holds where a message names a field twice.
    func last(_ number: Int) -> Field? {
        var found: Field?
        var reader = fields
        while let field = reader.next() {
            if field.number == number { found = field }
        }
        return found
    }

    /// The message in the field `number`, `nil` when there is none.
    func message(_ number: Int) -> ProtobufMessage? {
        last(number)?.message
    }

    struct FieldReader {
        private let bytes: ArraySlice<UInt8>
        private var position: Int
        /// Whether the bytes stopped being a message before their end. The fields before that place are read.
        private(set) var isDamaged = false

        init(bytes: ArraySlice<UInt8>) {
            self.bytes = bytes
            position = bytes.startIndex
        }

        /// The next field, `nil` after the last.
        mutating func next() -> Field? {
            guard !isDamaged, position < bytes.endIndex else { return nil }
            guard let key = varint(), key >> 3 > 0, key >> 3 < 1 << 29, let value = value(ofType: key & 7) else {
                isDamaged = true
                return nil
            }
            return Field(number: Int(key >> 3), value: value)
        }

        private mutating func value(ofType type: UInt64) -> Value? {
            switch type {
            case 0: return varint().map { .number($0) }
            case 1: return fixed(8).map { .fixed64($0) }
            case 5: return fixed(4).map { .fixed32(UInt32(truncatingIfNeeded: $0)) }
            case 2:
                guard let count = varint(), count <= UInt64(bytes.endIndex - position) else { return nil }
                let start = position
                position += Int(count)
                return .bytes(bytes[start..<position])
            // Groups, which the format gave up long ago.
            default: return nil
            }
        }

        private mutating func varint() -> UInt64? {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while position < bytes.endIndex, shift < 70 {
                let byte = bytes[position]
                position += 1
                if shift < 64 { value |= UInt64(byte & 0x7F) << shift }
                if byte & 0x80 == 0 { return value }
                shift += 7
            }
            return nil
        }

        private mutating func fixed(_ count: Int) -> UInt64? {
            guard bytes.endIndex - position >= count else { return nil }
            var value: UInt64 = 0
            for index in 0..<count { value |= UInt64(bytes[position + index]) << UInt64(8 * index) }
            position += count
            return value
        }
    }
}
