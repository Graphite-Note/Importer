/**
 * File: MD5.swift
 * ---------------
 * Layer: Core
 * Description: The MD5 checksum of bytes given piece by piece, by which an Evernote note names the pictures and files it
 *              shows. Written with the standard library alone.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

/// The MD5 checksum of RFC 1321, computed over bytes given piece by piece. It names a resource of an export, it guards
/// nothing.
public struct MD5: Sendable {
    private var state: (UInt32, UInt32, UInt32, UInt32) = (0x6745_2301, 0xEFCD_AB89, 0x98BA_DCFE, 0x1032_5476)
    /// The bytes given that do not fill a block of 64 yet.
    private var pending: [UInt8] = []
    private var byteCount: UInt64 = 0

    public init() {}

    /// Adds `bytes` to the checksum.
    public mutating func update(with bytes: [UInt8]) {
        byteCount &+= UInt64(bytes.count)
        var start = 0
        if !pending.isEmpty {
            let taken = min(64 - pending.count, bytes.count)
            pending.append(contentsOf: bytes[0..<taken])
            start = taken
            guard pending.count == 64 else { return }
            let block = pending
            process(block, at: 0)
            pending.removeAll(keepingCapacity: true)
        }
        while start + 64 <= bytes.count {
            process(bytes, at: start)
            start += 64
        }
        pending.append(contentsOf: bytes[start...])
    }

    /// The checksum of the bytes given so far, as 32 lowercase hexadecimal digits.
    public var hexadecimal: String {
        var copy = self
        let bitCount = byteCount &* 8
        var padding: [UInt8] = [0x80]
        while (copy.pending.count + padding.count) % 64 != 56 { padding.append(0) }
        for shift in stride(from: 0, to: 64, by: 8) { padding.append(UInt8(truncatingIfNeeded: bitCount >> UInt64(shift))) }
        copy.update(with: padding)
        let digits: [Character] = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "a", "b", "c", "d", "e", "f"]
        var text = ""
        for word in [copy.state.0, copy.state.1, copy.state.2, copy.state.3] {
            for shift in stride(from: 0, to: 32, by: 8) {
                let byte = Int((word >> UInt32(shift)) & 0xFF)
                text.append(digits[byte >> 4])
                text.append(digits[byte & 0xF])
            }
        }
        return text
    }

    /// The checksum of `bytes`, as 32 lowercase hexadecimal digits.
    public static func hexadecimal(of bytes: [UInt8]) -> String {
        var checksum = MD5()
        checksum.update(with: bytes)
        return checksum.hexadecimal
    }

    private mutating func process(_ bytes: [UInt8], at start: Int) {
        var words: [UInt32] = []
        words.reserveCapacity(16)
        for index in 0..<16 {
            let position = start + index * 4
            let low = UInt32(bytes[position]) | UInt32(bytes[position + 1]) << 8
            let high = UInt32(bytes[position + 2]) | UInt32(bytes[position + 3]) << 8
            words.append(low | high << 16)
        }
        var (first, second, third, fourth) = state
        for step in 0..<64 {
            let mixed: UInt32
            let word: Int
            switch step >> 4 {
            case 0:
                mixed = (second & third) | (~second & fourth)
                word = step
            case 1:
                mixed = (fourth & second) | (~fourth & third)
                word = (5 * step + 1) & 15
            case 2:
                mixed = second ^ third ^ fourth
                word = (3 * step + 5) & 15
            default:
                mixed = third ^ (second | ~fourth)
                word = (7 * step) & 15
            }
            let sum = first &+ mixed &+ MD5.sines[step] &+ words[word]
            let rotation = MD5.rotations[(step >> 4) * 4 + (step & 3)]
            first = fourth
            fourth = third
            third = second
            second = second &+ (sum << rotation | sum >> (32 - rotation))
        }
        state = (state.0 &+ first, state.1 &+ second, state.2 &+ third, state.3 &+ fourth)
    }

    private static let rotations: [UInt32] = [7, 12, 17, 22, 5, 9, 14, 20, 4, 11, 16, 23, 6, 10, 15, 21]

    /// The whole parts of 2^32 times the absolute sine of 1 to 64, as RFC 1321 lists them.
    private static let sines: [UInt32] = [
        0xD76A_A478, 0xE8C7_B756, 0x2420_70DB, 0xC1BD_CEEE, 0xF57C_0FAF, 0x4787_C62A, 0xA830_4613, 0xFD46_9501,
        0x6980_98D8, 0x8B44_F7AF, 0xFFFF_5BB1, 0x895C_D7BE, 0x6B90_1122, 0xFD98_7193, 0xA679_438E, 0x49B4_0821,
        0xF61E_2562, 0xC040_B340, 0x265E_5A51, 0xE9B6_C7AA, 0xD62F_105D, 0x0244_1453, 0xD8A1_E681, 0xE7D3_FBC8,
        0x21E1_CDE6, 0xC337_07D6, 0xF4D5_0D87, 0x455A_14ED, 0xA9E3_E905, 0xFCEF_A3F8, 0x676F_02D9, 0x8D2A_4C8A,
        0xFFFA_3942, 0x8771_F681, 0x6D9D_6122, 0xFDE5_380C, 0xA4BE_EA44, 0x4BDE_CFA9, 0xF6BB_4B60, 0xBEBF_BC70,
        0x289B_7EC6, 0xEAA1_27FA, 0xD4EF_3085, 0x0488_1D05, 0xD9D4_D039, 0xE6DB_99E5, 0x1FA2_7CF8, 0xC4AC_5665,
        0xF429_2244, 0x432A_FF97, 0xAB94_23A7, 0xFC93_A039, 0x655B_59C3, 0x8F0C_CC92, 0xFFEF_F47D, 0x8584_5DD1,
        0x6FA8_7E4F, 0xFE2C_E6E0, 0xA301_4314, 0x4E08_11A1, 0xF753_7E82, 0xBD3A_F235, 0x2AD7_D2BB, 0xEB86_D391,
    ]
}
