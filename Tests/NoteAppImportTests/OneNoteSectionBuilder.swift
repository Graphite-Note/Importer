/**
 * File: OneNoteSectionBuilder.swift
 * ---------------------------------
 * Layer: Tests
 * Description: Builds made-up pages of OneNote from the objects [MS-ONE] describes (2.2), for the writers of both forms,
 *              and the section and page of its example (3.1). No byte of it comes from a real notebook.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore
@testable import NoteAppImport

/// The kinds of objects only the tests name (MS-ONE 2.1.5 and 2.1.13).
enum OneNoteTestKind {
    static let pageMetadata: UInt32 = 0x0002_0030
    static let sectionMetadata: UInt32 = 0x0002_0031
    static let embeddedFileContainer: UInt32 = 0x0008_0036
    static let pictureContainer: UInt32 = 0x0008_0039
    static let tagDefinition: UInt32 = 0x0012_0043
    static let style: UInt32 = 0x0012_004D
}

/// A part of a paragraph and how it looks.
struct OneNoteTestRun {
    var text: String
    var properties: [OneNoteTestProperty]

    init(_ text: String, _ properties: [OneNoteTestProperty] = []) {
        self.text = text
        self.properties = properties
    }

    /// A run with yes or no properties alone, such as bold.
    static func styled(_ text: String, _ properties: UInt32...) -> OneNoteTestRun {
        var list: [OneNoteTestProperty] = []
        for property in properties { list.append(OneNoteTestProperty(property, .flag(true))) }
        return OneNoteTestRun(text, list)
    }
}

/// Builds the object space of a page.
struct OneNotePageBuilder {
    /// The GUIDs of the page's objects start with this number.
    let number: UInt64
    private(set) var objects: [OneNoteTestObject] = []
    /// What lies on the page.
    var items: [OneNoteIdentifier] = []
    var titleElements: [OneNoteIdentifier] = []
    var pageProperties: [OneNoteTestProperty] = []
    var metadata: [OneNoteTestProperty] = []
    var manifestProperties: [OneNoteTestProperty] = []
    var isEncrypted = false
    /// Objects of later revisions, which stand for those of the same identifier.
    var laterRevisions: [[OneNoteTestObject]] = []
    private var objectCount: UInt64 = 0

    init(number: UInt64, title: String? = nil) {
        self.number = number
        metadata.append(OneNoteTestProperty(OneNoteProperty.notebookManagementEntityGuid, .guid(identifierInLinks)))
        guard let title else { return }
        let text = paragraph([OneNoteTestRun(title)])
        titleElements = [line(text)]
        metadata.append(OneNoteTestProperty(OneNoteProperty.cachedTitleString, .text(title)))
    }

    /// The object space of the page.
    var space: OneNoteIdentifier {
        OneNoteIdentifier(guid: OneNoteGUID(first: number << 32 | 0xAAAA, last: 0x55), number: 1)
    }

    /// What links name the page by.
    var identifierInLinks: OneNoteGUID {
        OneNoteGUID(first: number << 32 | 0xBBBB, last: 0x66)
    }

    private mutating func newIdentifier() -> OneNoteIdentifier {
        objectCount += 1
        // A CompactID has eight bits for the number, so many objects need several GUIDs.
        let group = objectCount / 200
        let guid = OneNoteGUID(first: number << 32 | group + 1, last: 0x77)
        return OneNoteIdentifier(guid: guid, number: UInt32(objectCount % 200 + 1))
    }

    @discardableResult
    mutating func add(_ kind: UInt32, _ properties: [OneNoteTestProperty] = [], file: [UInt8]? = nil, fileName: String? = nil) -> OneNoteIdentifier {
        let identifier = newIdentifier()
        objects.append(OneNoteTestObject(identifier, kind, properties, file: file, fileName: fileName))
        return identifier
    }

    /// A paragraph of runs, each with an object that says how it looks.
    mutating func paragraph(_ runs: [OneNoteTestRun], style: OneNoteIdentifier? = nil, _ more: [OneNoteTestProperty] = []) -> OneNoteIdentifier {
        var text = ""
        var ends: [UInt32] = []
        var formats: [OneNoteIdentifier] = []
        for run in runs {
            text += run.text
            ends.append(UInt32(text.utf16.count))
            formats.append(add(OneNoteTestKind.style, run.properties))
        }
        ends.removeLast()
        var properties: [OneNoteTestProperty] = []
        properties.append(OneNoteTestProperty(OneNoteProperty.richEditTextUnicode, .text(text)))
        properties.append(OneNoteTestProperty(OneNoteProperty.textRunIndex, .integers(ends)))
        properties.append(OneNoteTestProperty(OneNoteProperty.textRunFormatting, .objects(formats)))
        if let style { properties.append(OneNoteTestProperty(OneNoteProperty.paragraphStyle, .object(style))) }
        properties.append(contentsOf: more)
        return add(OneNoteKind.richText, properties)
    }

    /// The style of a paragraph, by its name.
    mutating func style(_ name: String, _ more: [OneNoteTestProperty] = []) -> OneNoteIdentifier {
        var properties = [OneNoteTestProperty(OneNoteProperty.paragraphStyleIdentifier, .text(name))]
        properties.append(contentsOf: more)
        return add(OneNoteTestKind.style, properties)
    }

    /// A line of a block of text.
    mutating func line(_ content: OneNoteIdentifier?, list: OneNoteIdentifier? = nil, children: [OneNoteIdentifier] = []) -> OneNoteIdentifier {
        var properties: [OneNoteTestProperty] = []
        if let content { properties.append(OneNoteTestProperty(OneNoteProperty.contentChildNodes, .objects([content]))) }
        if let list { properties.append(OneNoteTestProperty(OneNoteProperty.listNodes, .objects([list]))) }
        if !children.isEmpty { properties.append(OneNoteTestProperty(OneNoteProperty.elementChildNodes, .objects(children))) }
        return add(OneNoteKind.outlineElement, properties)
    }

    /// A line of plain text.
    mutating func line(_ text: String, style: OneNoteIdentifier? = nil, list: OneNoteIdentifier? = nil, children: [OneNoteIdentifier] = []) -> OneNoteIdentifier {
        let content = paragraph([OneNoteTestRun(text)], style: style)
        return line(content, list: list, children: children)
    }

    /// A line of plain text with note tags.
    mutating func line(_ text: String, tags: [[OneNoteTestProperty]]) -> OneNoteIdentifier {
        let content = paragraph([OneNoteTestRun(text)], [OneNoteTestProperty(OneNoteProperty.noteTagStates, .sets(tags))])
        return line(content)
    }

    /// The bullet or number of a line. `format` is the number's own format, `nil` for a bullet (MS-ONE 2.3.20).
    mutating func list(_ format: UInt16?, restart: UInt32? = nil) -> OneNoteIdentifier {
        var pattern: [UInt16] = [0x2022]
        if let format { pattern = [0xFFFD, format, 0x2E] }
        var data = LittleEndianBytes()
        data.add16(pattern.count)
        for unit in pattern { data.add16(Int(unit)) }
        var properties = [OneNoteTestProperty(OneNoteProperty.numberListFormat, .data(data.bytes))]
        if let restart { properties.append(OneNoteTestProperty(OneNoteProperty.listRestart, .integer(restart))) }
        return add(OneNoteKind.numberList, properties)
    }

    /// What a note tag is.
    mutating func tag(_ label: String, shape: UInt16) -> OneNoteIdentifier {
        add(OneNoteTestKind.tagDefinition, [
            OneNoteTestProperty(OneNoteProperty.noteTagLabel, .text(label)),
            OneNoteTestProperty(OneNoteProperty.noteTagShape, .short(shape)),
        ])
    }

    /// A note tag on a paragraph.
    static func state(_ tag: OneNoteIdentifier, isDone: Bool = false) -> [OneNoteTestProperty] {
        [OneNoteTestProperty(OneNoteProperty.noteTagDefinition, .object(tag)),
         OneNoteTestProperty(OneNoteProperty.actionItemStatus, .short(isDone ? 1 : 0))]
    }

    /// A table of lines of text.
    mutating func table(_ rows: [[[OneNoteIdentifier]]]) -> OneNoteIdentifier {
        var rowNodes: [OneNoteIdentifier] = []
        for row in rows {
            var cellNodes: [OneNoteIdentifier] = []
            for cell in row { cellNodes.append(add(OneNoteKind.tableCell, [OneNoteTestProperty(OneNoteProperty.elementChildNodes, .objects(cell))])) }
            rowNodes.append(add(OneNoteKind.tableRow, [OneNoteTestProperty(OneNoteProperty.elementChildNodes, .objects(cellNodes))]))
        }
        return add(OneNoteKind.table, [OneNoteTestProperty(OneNoteProperty.elementChildNodes, .objects(rowNodes))])
    }

    /// A picture whose data is `file`, or the file beside the section named `fileName`.
    mutating func picture(_ file: [UInt8]?, fileName: String? = nil, _ more: [OneNoteTestProperty] = []) -> OneNoteIdentifier {
        let container = add(OneNoteTestKind.pictureContainer, file: file, fileName: fileName)
        var properties = [OneNoteTestProperty(OneNoteProperty.pictureContainer, .object(container))]
        properties.append(contentsOf: more)
        return add(OneNoteKind.image, properties)
    }

    mutating func attachedFile(_ file: [UInt8]?, named name: String, _ more: [OneNoteTestProperty] = []) -> OneNoteIdentifier {
        let container = add(OneNoteTestKind.embeddedFileContainer, file: file)
        var properties = [OneNoteTestProperty(OneNoteProperty.embeddedFileContainer, .object(container))]
        properties.append(OneNoteTestProperty(OneNoteProperty.embeddedFileName, .text(name)))
        properties.append(contentsOf: more)
        return add(OneNoteKind.embeddedFile, properties)
    }

    /// A block of text on the page.
    mutating func outline(_ lines: [OneNoteIdentifier], across: Float = 0, down: Float = 0) {
        items.append(add(OneNoteKind.outline, [
            OneNoteTestProperty(OneNoteProperty.elementChildNodes, .objects(lines)),
            OneNoteTestProperty(OneNoteProperty.offsetFromParentHorizontal, .distance(across)),
            OneNoteTestProperty(OneNoteProperty.offsetFromParentVertical, .distance(down)),
        ]))
    }

    /// The page as an object space.
    func built() -> OneNoteTestSpace {
        var page = self
        var properties = pageProperties
        properties.append(OneNoteTestProperty(OneNoteProperty.elementChildNodes, .objects(items)))
        if !titleElements.isEmpty {
            let outline = page.add(OneNoteKind.outline, [
                OneNoteTestProperty(OneNoteProperty.elementChildNodes, .objects(titleElements)),
                OneNoteTestProperty(OneNoteProperty.isTitleText, .flag(true)),
            ])
            let title = page.add(OneNoteKind.title, [OneNoteTestProperty(OneNoteProperty.elementChildNodes, .objects([outline]))])
            properties.append(OneNoteTestProperty(OneNoteProperty.structureElementChildNodes, .objects([title])))
        }
        let node = page.add(OneNoteKind.page, properties)
        var manifest = manifestProperties
        manifest.append(OneNoteTestProperty(OneNoteProperty.contentChildNodes, .objects([node])))
        let content = page.add(OneNoteKind.pageManifest, manifest)
        let record = page.add(OneNoteTestKind.pageMetadata, metadata)
        var revisions = [page.objects]
        revisions.append(contentsOf: laterRevisions)
        let roots = [OneNoteTestRoot(role: 1, object: content), OneNoteTestRoot(role: 2, object: record)]
        return OneNoteTestSpace(space, roots: roots, revisions: revisions, isEncrypted: isEncrypted)
    }
}

/// Builds a section of pages.
struct OneNoteSectionBuilder {
    var pages: [OneNotePageBuilder] = []
    var displayName: String?
    var isEncrypted = false
    /// Pages the section names that are nowhere in it.
    var missingPages: [OneNoteIdentifier] = []

    init(_ pages: [OneNotePageBuilder] = []) {
        self.pages = pages
    }

    private static func own(_ number: UInt32) -> OneNoteIdentifier {
        OneNoteIdentifier(guid: OneNoteGUID(first: 0x5EC7, last: 0x99), number: number)
    }

    /// The object spaces of the section, its own first.
    func built() -> [OneNoteTestSpace] {
        typealias Builder = OneNoteSectionBuilder
        var objects: [OneNoteTestObject] = []
        var series: [OneNoteIdentifier] = []
        var next: UInt32 = 10
        func add(_ space: OneNoteIdentifier, _ metadata: [OneNoteTestProperty]) {
            let record = Builder.own(next), node = Builder.own(next + 1)
            next += 2
            objects.append(OneNoteTestObject(record, OneNoteTestKind.pageMetadata, metadata))
            objects.append(OneNoteTestObject(node, OneNoteKind.pageSeries, [
                OneNoteTestProperty(OneNoteProperty.childGraphSpaceElementNodes, .spaces([space])),
                OneNoteTestProperty(OneNoteProperty.metaDataObjectsAboveGraphSpace, .objects([record])),
            ]))
            series.append(node)
        }
        for page in pages { add(page.space, page.metadata) }
        for page in missingPages { add(page, []) }
        let node = Builder.own(1), record = Builder.own(2)
        objects.append(OneNoteTestObject(node, OneNoteKind.section, [OneNoteTestProperty(OneNoteProperty.elementChildNodes, .objects(series))]))
        var properties: [OneNoteTestProperty] = []
        if let displayName { properties.append(OneNoteTestProperty(OneNoteProperty.sectionDisplayName, .text(displayName))) }
        objects.append(OneNoteTestObject(record, OneNoteTestKind.sectionMetadata, properties))
        let roots = [OneNoteTestRoot(role: 1, object: node), OneNoteTestRoot(role: 2, object: record)]
        let space = OneNoteIdentifier(guid: OneNoteGUID(first: 0x5EC7, last: 0x11), number: 1)
        var spaces = [OneNoteTestSpace(space, roots: roots, revisions: [objects], isEncrypted: isEncrypted)]
        for page in pages { spaces.append(page.built()) }
        return spaces
    }

    func bytes(_ form: OneNoteTestForm) -> [UInt8] {
        form.bytes(built())
    }
}

/// The moments of the tests.
enum OneNoteTestTime {
    /// 1 January 2010 at noon, as a FILETIME: tenths of microseconds since 1601.
    static let noon: UInt64 = 129_068_208_000_000_000
    /// 1 January 2010 at one o'clock, as a Time32: seconds since 1980 (MS-ONE 2.3.1).
    static let oneOClock: UInt32 = 946_818_000
}

/// The section with one page of MS-ONE 3.1: every object, with the properties the import reads and those beside them that
/// say something of a kind it reads. An object is named by the number the document gives it.
enum OneNoteExampleSection {
    static func own(_ number: UInt32) -> OneNoteIdentifier {
        OneNoteIdentifier(guid: guid("{9A416C35-236A-49A1-91FE-BD73076400A4}"), number: number)
    }

    private static func object(_ number: UInt32, _ kind: UInt32, _ properties: [OneNoteTestProperty]) -> OneNoteTestObject {
        OneNoteTestObject(own(number), kind, properties)
    }

    private static func property(_ identifier: UInt32, _ value: OneNoteTestValue) -> OneNoteTestProperty {
        OneNoteTestProperty(identifier, value)
    }

    private static func ascii(_ text: String) -> OneNoteTestValue {
        var bytes = Array(text.utf8)
        bytes.append(0)
        return .data(bytes)
    }

    private static func children(_ numbers: UInt32...) -> OneNoteTestValue {
        var list: [OneNoteIdentifier] = []
        for number in numbers { list.append(own(number)) }
        return .objects(list)
    }

    private static func text(_ number: UInt32, _ text: String, style: UInt32, formats: OneNoteTestValue, ends: [UInt32] = [], _ more: [OneNoteTestProperty] = []) -> OneNoteTestObject {
        var properties = [property(OneNoteProperty.textRunFormatting, formats), property(OneNoteProperty.paragraphStyle, .object(own(style)))]
        if !ends.isEmpty { properties.append(property(OneNoteProperty.textRunIndex, .integers(ends))) }
        properties.append(property(OneNoteProperty.textExtendedAscii, ascii(text)))
        properties.append(contentsOf: more)
        return object(number, OneNoteKind.richText, properties)
    }

    private static func style(_ number: UInt32, _ name: String, color: UInt32) -> OneNoteTestObject {
        let no = OneNoteTestValue.flag(false)
        var properties: [OneNoteTestProperty] = []
        for identifier in [OneNoteProperty.bold, OneNoteProperty.italic, OneNoteProperty.underline, OneNoteProperty.strikethrough,
            OneNoteProperty.superscript, OneNoteProperty.subscript] { properties.append(property(identifier, no)) }
        properties.append(property(OneNoteProperty.fontColor, .integer(color)))
        properties.append(property(OneNoteProperty.highlight, .integer(0xFF00_0000)))
        properties.append(property(OneNoteProperty.paragraphStyleIdentifier, .text(name)))
        return object(number, OneNoteTestKind.style, properties)
    }

    private static func runStyle(_ number: UInt32, isBold: Bool) -> OneNoteTestObject {
        let no = OneNoteTestValue.flag(false)
        var properties = [property(OneNoteProperty.mathFormatting, no), property(OneNoteProperty.hyperlink, no), property(OneNoteProperty.hidden, no)]
        if isBold { properties.append(property(OneNoteProperty.bold, .flag(true))) }
        return object(number, OneNoteTestKind.style, properties)
    }

    static let pageSpace = OneNoteIdentifier(guid: guid("{418BCA1D-C31E-4342-966B-B7949DA56A9F}"), number: 1)
    static let sectionSpace = OneNoteIdentifier(guid: guid("{CFDC64CA-6425-4223-903F-0B7D8A6690F9}"), number: 1)

    static var section: OneNoteTestSpace {
        OneNoteTestSpace(sectionSpace, roots: [OneNoteTestRoot(role: 1, object: own(2)), OneNoteTestRoot(role: 2, object: own(3))], revisions: [[
            object(2, OneNoteKind.section, [
                property(OneNoteProperty.notebookManagementEntityGuid, .guid(guid("{EC4D3F13-7AC6-4040-BDB4-9CA9A28A2BF1}"))),
                property(OneNoteProperty.elementChildNodes, children(4)),
                property(OneNoteProperty.topologyCreationTimeStamp, .long(OneNoteTestTime.noon)),
            ]),
            object(4, OneNoteKind.pageSeries, [
                property(OneNoteProperty.notebookManagementEntityGuid, .guid(guid("{19F4A846-43E1-4E20-9F1C-051DBF9D6209}"))),
                property(OneNoteProperty.childGraphSpaceElementNodes, .spaces([pageSpace])),
                property(OneNoteProperty.topologyCreationTimeStamp, .long(OneNoteTestTime.noon)),
                property(OneNoteProperty.metaDataObjectsAboveGraphSpace, children(6)),
            ]),
            object(3, OneNoteTestKind.sectionMetadata, [property(0x1D82, .integer(0x28))]),
            pageMetadata,
        ]])
    }

    private static var pageMetadata: OneNoteTestObject {
        object(6, OneNoteTestKind.pageMetadata, [
            property(OneNoteProperty.notebookManagementEntityGuid, .guid(guid("{F3167F8B-7E7B-4D2A-99FC-21C5AF8E5818}"))),
            property(OneNoteProperty.cachedTitleString, .text("Page Title")),
            property(0x1D82, .integer(0x28)),
            property(OneNoteProperty.topologyCreationTimeStamp, .long(OneNoteTestTime.noon)),
        ])
    }

    private static func element(_ number: UInt32, content: UInt32) -> OneNoteTestObject {
        object(number, OneNoteKind.outlineElement, [
            property(OneNoteProperty.lastModifiedTime, .integer(OneNoteTestTime.oneOClock)),
            property(OneNoteProperty.contentChildNodes, children(content)),
        ])
    }

    static var page: OneNoteTestSpace {
        let yes = OneNoteTestValue.flag(true)
        var objects: [OneNoteTestObject] = [pageMetadata]
        objects.append(object(7, OneNoteKind.pageManifest, [property(OneNoteProperty.contentChildNodes, children(0xA))]))
        objects.append(object(0xA, OneNoteKind.page, [
            property(OneNoteProperty.lastModifiedTime, .integer(OneNoteTestTime.oneOClock)),
            property(OneNoteProperty.elementChildNodes, children(0xB)),
            property(OneNoteProperty.structureElementChildNodes, children(0x11)),
            property(OneNoteProperty.cachedTitleStringFromPage, .text("Page Title")),
            property(OneNoteProperty.author, .text("Microsoft")),
        ]))
        objects.append(object(0xB, OneNoteKind.outline, [
            property(OneNoteProperty.elementChildNodes, children(0xC)),
            property(OneNoteProperty.offsetFromParentHorizontal, .distance(1)),
            property(OneNoteProperty.offsetFromParentVertical, .distance(2.4)),
        ]))
        objects.append(element(0xC, content: 0xD))
        objects.append(text(0xD, "Text with formatting", style: 0xE, formats: children(0xF, 0x10, 0xF), ends: [5, 9]))
        objects.append(object(0x11, OneNoteKind.title, [property(OneNoteProperty.elementChildNodes, children(0x12, 0x13))]))
        objects.append(object(0x12, OneNoteKind.outline, [
            property(OneNoteProperty.elementChildNodes, children(0x14)), property(OneNoteProperty.isTitleText, yes),
        ]))
        objects.append(element(0x14, content: 0x15))
        objects.append(text(0x15, "Page Title", style: 0x20, formats: children(0xF), [property(OneNoteProperty.isTitleText, yes)]))
        objects.append(object(0x13, OneNoteKind.outline, [
            property(OneNoteProperty.elementChildNodes, children(0x16, 0x17)), property(OneNoteProperty.isTitleDate, yes),
        ]))
        objects.append(element(0x16, content: 0x18))
        objects.append(element(0x17, content: 0x19))
        objects.append(text(0x18, "Friday, January 01, 2010", style: 0x21, formats: children(0xF), [property(OneNoteProperty.isTitleDate, yes)]))
        objects.append(text(0x19, "12:00 PM", style: 0x21, formats: children(0xF), [property(OneNoteProperty.isTitleTime, yes)]))
        objects.append(style(0xE, "p", color: 0xFF00_0000))
        objects.append(runStyle(0xF, isBold: false))
        objects.append(runStyle(0x10, isBold: true))
        objects.append(style(0x20, "PageTitle", color: 0xFF00_0000))
        objects.append(style(0x21, "PageDateTime", color: 0x0080_8080))
        return OneNoteTestSpace(pageSpace, roots: [OneNoteTestRoot(role: 1, object: own(7)), OneNoteTestRoot(role: 2, object: own(6))], revisions: [objects])
    }
}
