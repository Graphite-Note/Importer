/**
 * File: CivilDateTime.swift
 * -------------------------
 * Layer: Core
 * Description: A date and time of the calendar, from the seconds since 1970 an export counts or the ISO 8601 text it
 *              writes, as a property holds it, with the standard library alone.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

/// A date and a time of day of the Gregorian calendar, in no time zone of its own.
public struct CivilDateTime: Equatable, Sendable {
    public var year: Int
    public var month: Int
    public var day: Int
    public var hour = 0
    public var minute = 0
    public var second = 0

    /// The moment `seconds` after the start of 1970, in UTC. `nil` outside the years 1 to 9999.
    public init?(secondsSince1970 seconds: Int64) {
        guard (-62_135_596_800...253_402_300_799).contains(seconds) else { return nil }
        let days = seconds >= 0 ? seconds / 86_400 : (seconds - 86_399) / 86_400
        let rest = Int(seconds - days * 86_400)
        // Howard Hinnant's algorithm: days since 1 March of the year 0, in eras of 400 years.
        let shifted = days + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let monthFromMarch = (5 * dayOfYear + 2) / 153
        day = Int(dayOfYear - (153 * monthFromMarch + 2) / 5 + 1)
        month = Int(monthFromMarch < 10 ? monthFromMarch + 3 : monthFromMarch - 9)
        year = Int(yearOfEra + era * 400) + (monthFromMarch < 10 ? 0 : 1)
        hour = rest / 3_600
        minute = rest / 60 % 60
        second = rest % 60
    }

    /// The date and time of these numbers, `nil` when the calendar has no such one.
    public init?(year: Int, month: Int, day: Int, hour: Int = 0, minute: Int = 0, second: Int = 0) {
        guard (1...9_999).contains(year), (1...12).contains(month), (1...CivilDateTime.dayCount(ofMonth: month, year: year)).contains(day),
            (0...23).contains(hour), (0...59).contains(minute), (0...60).contains(second)
        else { return nil }
        self.year = year
        self.month = month
        self.day = day
        self.hour = hour
        self.minute = minute
        self.second = min(second, 59)
    }

    static func dayCount(ofMonth month: Int, year: Int) -> Int {
        switch month {
        case 2: return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    /// The seconds from the start of 1970 to this date and time, read as UTC.
    public var secondsSince1970: Int64 {
        let shiftedYear = Int64(month <= 2 ? year - 1 : year)
        let era = (shiftedYear >= 0 ? shiftedYear : shiftedYear - 399) / 400
        let yearOfEra = shiftedYear - era * 400
        let dayOfYear = Int64((153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1)
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return (era * 146_097 + dayOfEra - 719_468) * 86_400 + Int64(hour * 3_600 + minute * 60 + second)
    }

    /// The date as a property writes it (`2024-03-01`).
    public var dateText: String {
        CivilDateTime.padded(year, 4) + "-" + CivilDateTime.padded(month, 2) + "-" + CivilDateTime.padded(day, 2)
    }

    /// The date and time as a property writes them (`2024-03-01T14:30:00`).
    public var dateTimeText: String {
        dateText + "T" + CivilDateTime.padded(hour, 2) + ":" + CivilDateTime.padded(minute, 2) + ":" + CivilDateTime.padded(second, 2)
    }

    private static func padded(_ number: Int, _ width: Int) -> String {
        let digits = String(number)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }

    /// An ISO 8601 text read: its date and time as written, whether it has a time, and the seconds its time zone is
    /// ahead of UTC, `nil` when it names none.
    public struct ISO8601Reading: Equatable, Sendable {
        public var dateTime: CivilDateTime
        public var hasTime: Bool
        public var secondsAheadOfUTC: Int?

        /// The moment, a text without a time zone read as UTC.
        public var secondsSince1970: Int64 {
            dateTime.secondsSince1970 - Int64(secondsAheadOfUTC ?? 0)
        }
    }

    /// `text` read as ISO 8601, in its long form (`2024-03-01T14:30:00.123+01:00`, `2024-03-01 14:30`, `2024-03-01`) or
    /// its short one (`20240301T143000Z`). `nil` for anything else.
    public static func reading(iso8601 text: String) -> ISO8601Reading? {
        var cursor = DigitCursor(bytes: Array(text.trimmingSpacesAndLineBreaks().utf8))
        guard let year = cursor.number(4) else { return nil }
        let isLong = cursor.skip("-")
        guard let month = cursor.number(2) else { return nil }
        if isLong, !cursor.skip("-") { return nil }
        guard let day = cursor.number(2) else { return nil }
        if cursor.isAtEnd {
            return CivilDateTime(year: year, month: month, day: day).map { ISO8601Reading(dateTime: $0, hasTime: false, secondsAheadOfUTC: nil) }
        }
        guard cursor.skip("T") || cursor.skip("t") || cursor.skip(" "), let hour = cursor.number(2) else { return nil }
        let hasColons = cursor.skip(":")
        guard let minute = cursor.number(2) else { return nil }
        var second = 0
        if hasColons {
            if cursor.skip(":") {
                guard let read = cursor.number(2) else { return nil }
                second = read
            }
        } else if let read = cursor.number(2) {
            second = read
        }
        if cursor.skip(".") || cursor.skip(",") { cursor.skipDigits() }
        var ahead: Int?
        if cursor.skip("Z") || cursor.skip("z") {
            ahead = 0
        } else if !cursor.isAtEnd {
            let isAhead = cursor.skip("+")
            guard isAhead || cursor.skip("-"), let hours = cursor.number(2) else { return nil }
            _ = cursor.skip(":")
            ahead = (hours * 3_600 + (cursor.number(2) ?? 0) * 60) * (isAhead ? 1 : -1)
        }
        guard cursor.isAtEnd, let dateTime = CivilDateTime(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        else { return nil }
        return ISO8601Reading(dateTime: dateTime, hasTime: true, secondsAheadOfUTC: ahead)
    }
}

/// Digits and separators read one after the other.
private struct DigitCursor {
    let bytes: [UInt8]
    var position = 0

    var isAtEnd: Bool {
        position == bytes.count
    }

    /// The number of the next `count` bytes when all are digits.
    mutating func number(_ count: Int) -> Int? {
        guard position + count <= bytes.count else { return nil }
        var value = 0
        for byte in bytes[position..<(position + count)] {
            guard (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) else { return nil }
            value = value * 10 + Int(byte - UInt8(ascii: "0"))
        }
        position += count
        return value
    }

    mutating func skip(_ character: Unicode.Scalar) -> Bool {
        guard position < bytes.count, bytes[position] == UInt8(ascii: character) else { return false }
        position += 1
        return true
    }

    mutating func skipDigits() {
        while position < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[position]) { position += 1 }
    }
}
