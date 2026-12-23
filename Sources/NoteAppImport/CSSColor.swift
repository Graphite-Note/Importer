/**
 * File: CSSColor.swift
 * --------------------
 * Layer: Note apps
 * Description: The colors a page's styles name, as the importers write them: a text color by its hex, a background as
 *              the highlight or the mark nearest to it, and the grays that are only a page's default text left out.
 *
 * Authors: Bahey Shalash
 * Version: 0.2
 * Date: 23/12/2026
 */

import ImporterCore
import NotionImport

/// A color read from a style.
struct CSSColor: Equatable {
    var red: Int
    var green: Int
    var blue: Int

    /// A color of three parts from 0 to 255.
    init(red: Int, green: Int, blue: Int) {
        (self.red, self.green, self.blue) = (red, green, blue)
    }

    /// The color `text` names (`#e05a52`, `#e52`, `rgb(224, 90, 82)`, `red`), `nil` for one that is transparent or not known.
    init?(_ text: String) {
        let value = text.trimmingSpacesAndLineBreaks().lowercased()
        if value.hasPrefix("#") {
            let digits = value.dropFirst().compactMap { $0.hexDigitValue }
            guard digits.count == value.count - 1 else { return nil }
            switch digits.count {
            case 3, 4: (red, green, blue) = (digits[0] * 17, digits[1] * 17, digits[2] * 17)
            case 6, 8: (red, green, blue) = (digits[0] * 16 + digits[1], digits[2] * 16 + digits[3], digits[4] * 16 + digits[5])
            default: return nil
            }
            return
        }
        if value.hasPrefix("rgb"), let open = value.firstIndex(of: "("), let close = value.firstIndex(of: ")"), open < close {
            let numbers = value[value.index(after: open)..<close].split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" }).map { Double($0) ?? 0 }
            guard numbers.count >= 3, numbers.count < 4 || numbers[3] > 0, numbers.allSatisfy({ (0...255).contains($0) }) else { return nil }
            (red, green, blue) = (Int(numbers[0]), Int(numbers[1]), Int(numbers[2]))
            return
        }
        guard let named = CSSColor.named[value] else { return nil }
        (red, green, blue) = named
    }

    private static let named: [String: (Int, Int, Int)] = [
        "black": (0, 0, 0), "white": (255, 255, 255), "red": (255, 0, 0), "green": (0, 128, 0), "blue": (0, 0, 255),
        "yellow": (255, 255, 0), "orange": (255, 165, 0), "purple": (128, 0, 128), "pink": (255, 192, 203), "gray": (128, 128, 128),
        "grey": (128, 128, 128), "brown": (165, 42, 42), "lime": (0, 255, 0), "aqua": (0, 255, 255), "cyan": (0, 255, 255),
        "teal": (0, 128, 128), "navy": (0, 0, 128), "fuchsia": (255, 0, 255), "magenta": (255, 0, 255), "maroon": (128, 0, 0),
        "olive": (128, 128, 0), "silver": (192, 192, 192), "lightyellow": (255, 255, 224), "gold": (255, 215, 0),
    ]

    /// The color as `#rrggbb`.
    var hexadecimal: String {
        "#" + [red, green, blue].map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }

    /// How far apart the color's parts are: small for grays, white and black.
    private var spread: Int {
        max(red, green, blue) - min(red, green, blue)
    }

    /// The color's hex as a text color. `nil` for black, white and the darkest and lightest grays: a page's default text,
    /// which must follow the theme it is read in.
    var textColor: String? {
        if spread < 24 {
            let lightness = (red + green + blue) / 3
            return (90...200).contains(lightness) ? NotionColors.textColor(named: "gray") : nil
        }
        return hexadecimal
    }

    /// The name of Notion's background nearest to the color (`yellow`), `nil` for white, black and light grays: a page's
    /// own background.
    var backgroundName: String? {
        guard spread >= 24 else {
            let lightness = (red + green + blue) / 3
            return (90...200).contains(lightness) ? "gray" : nil
        }
        let highest = Double(max(red, green, blue)), range = Double(spread)
        let hue: Double
        if red >= green, red >= blue {
            hue = 60 * (Double(green - blue) / range)
        } else if green >= blue {
            hue = 60 * (Double(blue - red) / range + 2)
        } else {
            hue = 60 * (Double(red - green) / range + 4)
        }
        switch hue < 0 ? hue + 360 : hue {
        case 0..<18: return highest < 180 ? "brown" : "red"
        case 18..<43: return highest < 180 ? "brown" : "orange"
        case 43..<70: return "yellow"
        case 70..<165: return "green"
        case 165..<195: return "teal"
        case 195..<255: return "blue"
        case 255..<295: return "purple"
        case 295..<345: return "pink"
        default: return "red"
        }
    }

    /// `inlines` on the background Notion calls `name`: yellow as a highlight, another as a mark in that color, as the
    /// Notion importer writes them.
    static func highlighted(_ inlines: [MarkdownInline], colorName name: String) -> [MarkdownInline] {
        guard name != "yellow", let color = NotionColors.backgroundColor(named: name) else { return [.highlight(inlines)] }
        return [.backgroundColor(color, inlines)]
    }
}

/// The declarations of a `style` attribute.
struct CSSDeclarations {
    private var values: [String: String] = [:]

    init(_ style: String?) {
        guard let style, !style.isEmpty else { return }
        for declaration in style.split(separator: ";") {
            guard let colon = declaration.firstIndex(of: ":") else { continue }
            let name = declaration[..<colon].trimmingSpacesAndLineBreaks().lowercased()
            values[name] = declaration[declaration.index(after: colon)...].trimmingSpacesAndLineBreaks()
        }
    }

    subscript(name: String) -> String? {
        values[name]
    }

    /// Evernote's own declaration `name`, which it has written with one hyphen or two before it, and with `en` or
    /// `evernote` after them.
    func evernote(_ name: String) -> String? {
        values["--en-" + name] ?? values["-en-" + name] ?? values["-evernote-" + name] ?? values["--evernote-" + name]
    }
}
