/**
 * File: OneNotePage.swift
 * -----------------------
 * Layer: Note apps
 * Description: A page of a OneNote section and what is on it, read from the objects of its section: outlines with their
 *              paragraphs, lists, tables, pictures and files, in the order they are read.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore

/// A page of a section.
struct OneNotePage {
    /// The title on one line, empty when the page has none.
    var title = ""
    var created: Int64?
    var modified: Int64?
    var author: String?
    /// How many conflict pages OneNote keeps of it.
    var conflictPageCount = 0
    var hasEarlierVersions = false
    var isConflictPage = false
    /// Whether it is one of those OneNote keeps after they were deleted.
    var isDeleted = false
    /// How far it is moved in below the page before it: 1 for a page, 2 and 3 for a subpage.
    var level = 1
    /// What the links to it name it by.
    var identifier: OneNoteGUID?
    /// The labels of the note tags on it that become tags.
    var tagLabels: Set<String> = []
    /// What is on the page, from the top to the bottom, then from the left to the right.
    var items: [Item] = []
    var findings = ReaderFindings()

    enum Item {
        /// A block of text.
        case outline([OneNoteElement])
        /// What lies on the page itself.
        case content(OneNoteContent)
    }

    /// Every picture and file of the page, in the order they are read.
    var storedFiles: [OneNoteFileUse] {
        var files: [OneNoteFileUse] = []
        for item in items {
            switch item {
            case .outline(let elements): for element in elements { element.collectFiles(into: &files) }
            case .content(let content): content.collectFiles(into: &files)
            }
        }
        return files
    }
}

/// A file a page shows, and the name it should get.
struct OneNoteFileUse {
    var file: OneNoteStoredFile
    /// Its name in OneNote, empty for a picture that has none.
    var name: String
}

/// One line of a block of text, with those below it.
struct OneNoteElement {
    /// The bullet or number before it.
    var list: OneNoteList?
    /// `nil` when it holds nothing that could be read.
    var content: OneNoteContent?
    var children: [OneNoteElement] = []

    fileprivate func collectFiles(into files: inout [OneNoteFileUse]) {
        content?.collectFiles(into: &files)
        for child in children { child.collectFiles(into: &files) }
    }
}

/// What stands on a line of a block of text, or on the page itself.
indirect enum OneNoteContent {
    case text(OneNoteParagraph)
    case picture(OneNotePicture)
    case file(OneNoteAttachedFile)
    /// The rows of a table, their cells, and the lines of each.
    case table([[[OneNoteElement]]], tags: [OneNoteTag])

    fileprivate func collectFiles(into files: inout [OneNoteFileUse]) {
        switch self {
        case .text: break
        case .picture(let picture): files.append(OneNoteFileUse(file: picture.file, name: picture.name))
        case .file(let file): files.append(OneNoteFileUse(file: file.file, name: file.name))
        case .table(let rows, _): for element in rows.joined().joined() { element.collectFiles(into: &files) }
        }
    }
}

/// A picture on a page.
struct OneNotePicture {
    var file: OneNoteStoredFile
    var name: String
    /// What it shows, in words.
    var description: String
    /// Where a click on it leads.
    var address: String?
    var tags: [OneNoteTag]
}

/// A file or a recording on a page.
struct OneNoteAttachedFile {
    var file: OneNoteStoredFile
    var name: String
    var tags: [OneNoteTag]
}

/// The bullet or number of a line (MS-ONE 2.3.20).
struct OneNoteList: Equatable {
    /// What is before and after the number, with the place of the number. For a bullet, the bullet.
    var pattern: [UInt16]
    /// How the number is written, `nil` for a bullet: 0 for 1, 2, 3, then I, i, A and a (MS-OSHARED 2.2.1.3, MSONFC).
    var numberFormat: UInt16?
    /// The number to go on from, where it is not the next one.
    var restart: Int?

    /// Stands before the format of the number.
    private static let numberMark: UInt16 = 0xFFFD

    init(format: [UInt16], restart: Int?) {
        // The first character is how many follow.
        pattern = Array(format.dropFirst().prefix(Int(format.first ?? 0)))
        if let mark = pattern.firstIndex(of: OneNoteList.numberMark), mark + 1 < pattern.count { numberFormat = pattern[mark + 1] }
        self.restart = restart
    }
}

/// A note tag of OneNote: a mark such as "To Do", "Important" or "Follow up today" (MS-ONE 2.1.9).
struct OneNoteTag {
    var label: String
    /// The number of its icon.
    var shape: UInt64
    var isDone: Bool
    var dueDate: Int64?

    /// The icons a person can check off (2.3.86).
    var isCheckable: Bool {
        switch shape {
        case 1...12, 28, 30, 32, 48, 50, 52, 69, 71, 73, 89...99: return true
        default: return false
        }
    }

    /// Whether it is one of the plain check boxes, whose name says nothing more than the box does.
    var isPlainCheckBox: Bool {
        (1...3).contains(shape) && ["to do", "onenote tag \(shape)"].contains(label.lowercased())
    }
}

/// How the characters of a run look.
struct OneNoteCharacterStyle: Equatable {
    var isBold = false
    var isItalic = false
    var isUnderlined = false
    var isStruckOut = false
    var isSuperscript = false
    var isSubscript = false
    var color: CSSColor?
    var highlight: CSSColor?
    var isLink = false
    var isHidden = false
    var isMath = false
    var isObject = false

    init() {}

    /// The style `properties` give, over the one of their paragraph.
    init(_ properties: OneNotePropertySet, over base: OneNoteCharacterStyle) {
        func flag(_ property: UInt32, _ inherited: Bool) -> Bool { properties.flag(property) ?? inherited }
        isBold = flag(OneNoteProperty.bold, base.isBold)
        isItalic = flag(OneNoteProperty.italic, base.isItalic)
        isUnderlined = flag(OneNoteProperty.underline, base.isUnderlined)
        isStruckOut = flag(OneNoteProperty.strikethrough, base.isStruckOut)
        isSuperscript = flag(OneNoteProperty.superscript, base.isSuperscript)
        isSubscript = flag(OneNoteProperty.subscript, base.isSubscript)
        color = OneNoteCharacterStyle.color(properties.number(OneNoteProperty.fontColor), else: base.color)
        highlight = OneNoteCharacterStyle.color(properties.number(OneNoteProperty.highlight), else: base.highlight)
        // The text of a link, and what shows it (2.3.75 and 2.3.77).
        isLink = flag(OneNoteProperty.hyperlink, false) || flag(OneNoteProperty.hyperlinkProtected, false)
        isHidden = flag(OneNoteProperty.hidden, false)
        isMath = flag(OneNoteProperty.mathFormatting, false)
        isObject = flag(OneNoteProperty.textRunIsEmbeddedObject, false)
    }

    /// A COLORREF (MS-ONE 2.2.8): the red in the lowest byte. One with something in the highest byte is the default color.
    static func color(_ value: UInt64?, else inherited: CSSColor?) -> CSSColor? {
        guard let value else { return inherited }
        guard value >> 24 == 0 else { return nil }
        return CSSColor(red: Int(value & 0xFF), green: Int(value >> 8 & 0xFF), blue: Int(value >> 16 & 0xFF))
    }
}

/// A paragraph: its text in runs of one style each.
struct OneNoteParagraph {
    struct Run {
        var text: String
        var style: OneNoteCharacterStyle
    }

    var runs: [Run] = []
    /// The name of its style: `h1`, `p`, `code`.
    var styleName = ""
    var isAligned = false
    var tags: [OneNoteTag] = []

    var plainText: String {
        runs.filter { !$0.style.isHidden }.map { OneNoteParagraph.withoutMarks($0.text) }.joined()
    }

    /// `text` without the characters OneNote keeps for itself, which stand for nothing a person reads: those Unicode sets
    /// apart for such use, U+FDD0 to U+FDEF.
    static func withoutMarks(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { isMark($0) }) else { return text }
        var kept = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where !isMark(scalar) { kept.append(scalar) }
        return String(kept)
    }

    static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        (0xFDD0...0xFDEF).contains(scalar.value)
    }
}

// MARK: - Reading

/// Reads the pages of a section.
struct OneNotePageReader {
    private var file: OneNoteSectionFile
    private let space: OneNoteObjectSpace
    private var findings = ReaderFindings()
    /// The objects that were read: each is written once, which also ends a circle of them.
    private var used: Set<OneNoteIdentifier> = []
    /// Styles and definitions of tags, which many objects share.
    private var shared: [OneNoteIdentifier: OneNotePropertySet] = [:]
    private var tagLabels: Set<String> = []

    /// How deep lines are followed below each other. OneNote gives them 31 levels (2.3.8), and a table starts anew.
    private static let maximumDepth = 64

    /// The page in the object space `space` of `file`. `metadata` is what the section says of it, for what the page does not say.
    static func page(in space: OneNoteObjectSpace, metadata: OneNotePropertySet, of file: inout OneNoteSectionFile) async throws -> OneNotePage {
        var reader = OneNotePageReader(file: file, space: space)
        defer { file = reader.file }
        return try await reader.page(metadata)
    }

    private init(file: OneNoteSectionFile, space: OneNoteObjectSpace) {
        self.file = file
        self.space = space
    }

    /// The seconds from the start of 1970 to that of 1980, where a Time32 starts (2.3.1).
    private static let startOf1980: Int64 = 315_532_800
    /// The seconds from the start of 1601, where a FILETIME starts, to that of 1970.
    private static let startOf1970: Int64 = 11_644_473_600

    static func seconds(time32 value: UInt64?) -> Int64? {
        guard let value, value != 0, value <= UInt64(UInt32.max) else { return nil }
        return startOf1980 + Int64(value)
    }

    static func seconds(fileTime value: UInt64?) -> Int64? {
        guard let value, value != 0 else { return nil }
        return Int64(value / 10_000_000) - startOf1970
    }

    /// The properties of the object that has `role` in `space`, empty when there is none.
    static func root(_ role: UInt32, of space: OneNoteObjectSpace, in file: inout OneNoteSectionFile) async throws -> OneNotePropertySet {
        guard let identifier = space.roots[role], let object = space.objects[identifier] else { return OneNotePropertySet() }
        return try await file.properties(of: object, in: space)
    }

    // MARK: Objects

    /// The kind and the properties of an object that is part of the page, `nil` when it cannot be read, which is noted.
    private mutating func take(_ identifier: OneNoteIdentifier) async -> (kind: UInt32, properties: OneNotePropertySet)? {
        guard let object = space.objects[identifier] else {
            findings.add(.leftOut, "something the page refers to is not in the section's file")
            return nil
        }
        guard used.insert(identifier).inserted else {
            findings.add(.simplified, "something the page names twice was written once")
            return nil
        }
        do {
            return (object.kind, try await file.properties(of: object, in: space))
        } catch {
            findings.add(.failed, "something on the page could not be read: \(ImportReport.text(describing: error))")
            return nil
        }
    }

    /// The properties of an object that several others may refer to.
    private mutating func sharedProperties(_ identifier: OneNoteIdentifier?) async -> OneNotePropertySet {
        guard let identifier, !identifier.isNull else { return OneNotePropertySet() }
        if let known = shared[identifier] { return known }
        var properties = OneNotePropertySet()
        do {
            if let object = space.objects[identifier] {
                properties = try await file.properties(of: object, in: space)
            } else {
                findings.add(.simplified, "a style or a tag the page refers to is not in the section's file")
            }
        } catch {
            findings.add(.simplified, "a style or a tag could not be read: \(ImportReport.text(describing: error))")
        }
        shared[identifier] = properties
        return properties
    }

    private mutating func noteUnknown(_ kind: UInt32) {
        findings.add(.leftOut, "an object of a kind the published format does not describe was left out (\(OneNoteNumber.hexadecimal(kind))). Drawings in ink are such objects")
    }

    // MARK: The page

    private mutating func page(_ outerMetadata: OneNotePropertySet) async throws -> OneNotePage {
        guard let root = space.roots[OneNoteObjectSpace.contentRole], let manifest = await take(root) else { throw ReportedError("its content is not in the section's file") }
        guard manifest.kind == OneNoteKind.pageManifest else { throw ReportedError("it is not a page but an object of kind \(OneNoteNumber.hexadecimal(manifest.kind))") }
        guard let node = manifest.properties.objects(OneNoteProperty.contentChildNodes).first, let read = await take(node), read.kind == OneNoteKind.page else {
            throw ReportedError("its content is not in the section's file")
        }
        let properties = read.properties
        var metadata = OneNotePropertySet()
        do {
            metadata = try await OneNotePageReader.root(OneNoteObjectSpace.metadataRole, of: space, in: &file)
        } catch {
            findings.add(.simplified, "the page's own record of its times could not be read: \(ImportReport.text(describing: error))")
        }

        var page = OneNotePage()
        page.conflictPageCount = manifest.properties.spaces(OneNoteProperty.childGraphSpaceElementNodes).count
        page.hasEarlierVersions = metadata.flag(OneNoteProperty.hasVersionPages) ?? false
        page.isConflictPage = properties.flag(OneNoteProperty.isConflictPage) ?? false
        page.isDeleted = (metadata.flag(OneNoteProperty.isDeletedGraphSpaceContent) ?? outerMetadata.flag(OneNoteProperty.isDeletedGraphSpaceContent)) ?? false
        page.level = Int(clamping: min(3, metadata.number(OneNoteProperty.pageLevel) ?? outerMetadata.number(OneNoteProperty.pageLevel) ?? 1))
        page.identifier = metadata.guid(OneNoteProperty.notebookManagementEntityGuid) ?? outerMetadata.guid(OneNoteProperty.notebookManagementEntityGuid)
        page.author = properties.text(OneNoteProperty.author)
        page.created = OneNotePageReader.seconds(fileTime: metadata.number(OneNoteProperty.topologyCreationTimeStamp) ?? outerMetadata.number(OneNoteProperty.topologyCreationTimeStamp))
        page.modified = OneNotePageReader.seconds(time32: properties.number(OneNoteProperty.lastModifiedTime))

        var title: [OneNoteElement] = []
        for identifier in properties.objects(OneNoteProperty.structureElementChildNodes) {
            guard let node = await take(identifier) else { continue }
            guard node.kind == OneNoteKind.title else {
                noteUnknown(node.kind)
                continue
            }
            for identifier in node.properties.objects(OneNoteProperty.elementChildNodes) {
                guard let outline = await take(identifier) else { continue }
                // The date and time below the title are those of the page's properties.
                if outline.properties.flag(OneNoteProperty.isTitleDate) == true { continue }
                title += await elements(outline.properties.objects(OneNoteProperty.elementChildNodes), depth: 1)
            }
        }
        page.title = titleText(of: title)
        for name in [properties.text(OneNoteProperty.cachedTitleStringFromPage), metadata.text(OneNoteProperty.cachedTitleString),
            outerMetadata.text(OneNoteProperty.cachedTitleString)] where page.title.isEmpty {
            page.title = OneNotePageReader.oneLine(name ?? "")
        }
        // A title is the note's name, and only what a name cannot say is written again.
        if title.contains(where: { OneNotePageReader.saysMoreThanText($0) }) { page.items.append(.outline(title)) }

        var placed: [(item: OneNotePage.Item, vertical: Float, horizontal: Float)] = []
        for identifier in properties.objects(OneNoteProperty.elementChildNodes) {
            guard let object = await take(identifier) else { continue }
            var item: OneNotePage.Item?
            if object.kind == OneNoteKind.outline {
                item = .outline(await elements(object.properties.objects(OneNoteProperty.elementChildNodes), depth: 0))
            } else if object.kind == OneNoteKind.title {
                continue
            } else {
                item = await content(object.kind, object.properties, depth: 0).map { .content($0) }
            }
            if let item {
                placed.append((item, object.properties.distance(OneNoteProperty.offsetFromParentVertical), object.properties.distance(OneNoteProperty.offsetFromParentHorizontal)))
            }
        }
        // In the order of the file where two are at one place.
        let order = placed.indices.sorted { left, right in
            let (one, other) = (placed[left], placed[right])
            if one.vertical != other.vertical { return one.vertical < other.vertical }
            return one.horizontal != other.horizontal ? one.horizontal < other.horizontal : left < right
        }
        page.items += order.map { placed[$0].item }
        page.findings = findings
        page.tagLabels = tagLabels
        return page
    }

    private func titleText(of elements: [OneNoteElement]) -> String {
        var lines: [String] = []
        for element in elements {
            if case .text(let paragraph)? = element.content { lines.append(paragraph.plainText) }
        }
        return OneNotePageReader.oneLine(lines.joined(separator: " "))
    }

    private static func saysMoreThanText(_ element: OneNoteElement) -> Bool {
        guard element.children.isEmpty else { return true }
        switch element.content {
        case .text(let paragraph)?: return !paragraph.tags.isEmpty || paragraph.runs.contains { $0.style.isLink || $0.style.isObject }
        case nil: return false
        default: return true
        }
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0 == "\u{B}" || $0 == "\u{2028}" }).joined(separator: " ")
    }

    // MARK: Lines

    /// The lines `identifiers` name, those of a group as if they stood without it.
    private mutating func elements(_ identifiers: [OneNoteIdentifier], depth: Int) async -> [OneNoteElement] {
        guard depth < OneNotePageReader.maximumDepth else {
            if !identifiers.isEmpty { findings.add(.leftOut, "lines more than \(OneNotePageReader.maximumDepth) levels deep were left out") }
            return []
        }
        var elements: [OneNoteElement] = []
        for identifier in identifiers {
            guard let object = await take(identifier) else { continue }
            let children = object.properties.objects(OneNoteProperty.elementChildNodes)
            switch object.kind {
            case OneNoteKind.outlineGroup: elements += await self.elements(children, depth: depth + 1)
            case OneNoteKind.outlineElement:
                var element = OneNoteElement()
                for identifier in object.properties.objects(OneNoteProperty.listNodes).prefix(1) { element.list = await list(identifier) }
                for identifier in object.properties.objects(OneNoteProperty.contentChildNodes) {
                    guard let node = await take(identifier) else { continue }
                    guard let content = await content(node.kind, node.properties, depth: depth) else { continue }
                    if element.content == nil {
                        element.content = content
                    } else {
                        // The format has one, and a second has its own line.
                        elements.append(element)
                        element = OneNoteElement(list: nil, content: content)
                    }
                }
                element.children = await self.elements(children, depth: depth + 1)
                elements.append(element)
            default: noteUnknown(object.kind)
            }
        }
        return elements
    }

    private mutating func list(_ identifier: OneNoteIdentifier) async -> OneNoteList? {
        guard let node = await take(identifier), node.kind == OneNoteKind.numberList else { return nil }
        let format = OneNoteText.units(utf16: node.properties.data(OneNoteProperty.numberListFormat) ?? [])
        return OneNoteList(format: format, restart: node.properties.number(OneNoteProperty.listRestart).flatMap { Int(exactly: $0) })
    }

    /// What an object of a line, or of the page itself, is.
    private mutating func content(_ kind: UInt32, _ properties: OneNotePropertySet, depth: Int) async -> OneNoteContent? {
        switch kind {
        case OneNoteKind.richText: return .text(await paragraph(properties))
        case OneNoteKind.image: return .picture(await picture(properties))
        case OneNoteKind.embeddedFile:
            let name = properties.text(OneNoteProperty.embeddedFileName) ?? ""
            let file = OneNoteAttachedFile(file: storedFile(properties.objects(OneNoteProperty.embeddedFileContainer).first), name: name, tags: await tags(properties))
            return .file(file)
        case OneNoteKind.table: return await table(properties, depth: depth)
        default:
            noteUnknown(kind)
            return nil
        }
    }

    private mutating func table(_ properties: OneNotePropertySet, depth: Int) async -> OneNoteContent {
        var rows: [[[OneNoteElement]]] = []
        for identifier in properties.objects(OneNoteProperty.elementChildNodes) {
            guard let row = await take(identifier) else { continue }
            guard row.kind == OneNoteKind.tableRow else {
                noteUnknown(row.kind)
                continue
            }
            var cells: [[OneNoteElement]] = []
            for identifier in row.properties.objects(OneNoteProperty.elementChildNodes) {
                guard let cell = await take(identifier), cell.kind == OneNoteKind.tableCell else {
                    cells.append([])
                    continue
                }
                cells.append(await elements(cell.properties.objects(OneNoteProperty.elementChildNodes), depth: depth + 1))
            }
            rows.append(cells)
        }
        return .table(rows, tags: await tags(properties))
    }

    // MARK: Files

    /// Where the file is that the object `identifier` stands for.
    private mutating func storedFile(_ identifier: OneNoteIdentifier?) -> OneNoteStoredFile {
        guard let identifier else { return .missing("the section says nothing of its data") }
        guard let object = space.objects[identifier], case .file(let file) = object.content else { return .missing("the section's file does not hold its data") }
        return file
    }

    private mutating func picture(_ properties: OneNotePropertySet) async -> OneNotePicture {
        var file = storedFile(properties.objects(OneNoteProperty.pictureContainer).first)
        if case .missing = file, let web = properties.objects(OneNoteProperty.webPictureContainer).first { file = storedFile(web) }
        if properties.text(OneNoteProperty.richEditTextUnicode) != nil { findings.addOnce("the text OneNote had recognised in pictures was left out: the pictures hold it") }
        return OneNotePicture(file: file, name: properties.text(OneNoteProperty.imageFilename) ?? "",
                              description: OneNotePageReader.oneLine(properties.text(OneNoteProperty.imageAltText) ?? ""),
                              address: properties.text(OneNoteProperty.hyperlinkUrl), tags: await tags(properties))
    }

    // MARK: Text

    private mutating func paragraph(_ properties: OneNotePropertySet) async -> OneNoteParagraph {
        var paragraph = OneNoteParagraph()
        let style = await sharedProperties(properties.objects(OneNoteProperty.paragraphStyle).first)
        paragraph.styleName = style.text(OneNoteProperty.paragraphStyleIdentifier) ?? ""
        paragraph.isAligned = (properties.number(OneNoteProperty.paragraphAlignment) ?? style.number(OneNoteProperty.paragraphAlignment) ?? 0) != 0
        paragraph.tags = await tags(properties)

        // The style of a heading or of code is how that looks, which its Markdown has already.
        let base = OneNoteMarkdown.isNamed(paragraph.styleName) ? OneNoteCharacterStyle() : OneNoteCharacterStyle(style, over: OneNoteCharacterStyle())
        var units = OneNoteText.units(utf16: properties.data(OneNoteProperty.richEditTextUnicode) ?? [])
        if let end = units.firstIndex(of: 0) { units.removeSubrange(end...) }
        if units.isEmpty { units = OneNoteText.units(extendedASCII: properties.data(OneNoteProperty.textExtendedAscii) ?? []).filter { $0 != 0 } }
        let formats = properties.objectsInPlace(OneNoteProperty.textRunFormatting)
        var ends: [Int] = []
        var numbers = OneNoteByteReader(properties.data(OneNoteProperty.textRunIndex) ?? [])
        while let end = try? numbers.uint32() { ends.append(Int(end)) }

        var start = 0
        for index in 0...ends.count where start < units.count {
            var end = index < ends.count ? min(max(ends[index], start), units.count) : units.count
            // Not between the two halves of one character.
            if end > start, end < units.count, UTF16.isLeadSurrogate(units[end - 1]), UTF16.isTrailSurrogate(units[end]) { end += 1 }
            guard end > start else { continue }
            let format = await sharedProperties(index < formats.count ? formats[index] : nil)
            paragraph.runs.append(OneNoteParagraph.Run(text: String(decoding: units[start..<end], as: UTF16.self), style: OneNoteCharacterStyle(format, over: base)))
            start = end
        }
        return paragraph
    }

    /// The note tags of an object (2.2.42).
    private mutating func tags(_ properties: OneNotePropertySet) async -> [OneNoteTag] {
        var tags: [OneNoteTag] = []
        for state in properties.sets(OneNoteProperty.noteTagStates) {
            // A tag names its definition. A task says itself what it is.
            let definition = await sharedProperties(state.objects(OneNoteProperty.noteTagDefinition).first)
            let shape = state.number(OneNoteProperty.noteTagShape) ?? definition.number(OneNoteProperty.noteTagShape) ?? 0
            let status = state.number(OneNoteProperty.actionItemStatus) ?? 0
            var label = OneNotePageReader.oneLine(definition.text(OneNoteProperty.noteTagLabel) ?? "")
            if label.isEmpty {
                let number = state.number(OneNoteProperty.actionItemType) ?? definition.number(OneNoteProperty.actionItemType) ?? 0
                label = OneNotePageReader.taskNames[number] ?? "OneNote tag \(shape)"
            }
            let tag = OneNoteTag(label: label, shape: shape, isDone: status & 1 != 0 || (state.number(OneNoteProperty.noteTagCompleted) ?? 0) != 0,
                                 dueDate: OneNotePageReader.seconds(time32: state.number(OneNoteProperty.taskTagDueDate)))
            if !tag.isPlainCheckBox { tagLabels.insert(label) }
            tags.append(tag)
        }
        return tags
    }

    /// The tasks of Outlook, by the kinds of 2.3.85.
    private static let taskNames: [UInt64: String] = [
        100: "Follow up today", 101: "Follow up tomorrow", 102: "Follow up this week", 103: "Follow up next week", 104: "Follow up", 105: "Follow up",
    ]
}
