/**
 * File: EvernoteExportReader.swift
 * --------------------------------
 * Layer: Note apps
 * Description: Reads an Evernote export (.enex) note by note, the files inside it given in pieces as they are decoded,
 *              so that a notebook of gigabytes is never held whole. A file cut short gives the notes it holds and the
 *              part of its last one.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 22/12/2026
 */

import ImporterCore

/// A picture or file attached to a note, without its bytes.
struct EvernoteResource: Sendable {
    var mediaType = ""
    var fileName = ""
    /// Whether all of its bytes were in the export.
    var isComplete = false
}

/// A task of a note, as Evernote exports it since version 10.
struct EvernoteTask: Sendable {
    var title = ""
    var isDone = false
    var isFlagged = false
    /// Evernote's order among the tasks of a group, compared as text.
    var sortWeight = ""
    var group = ""
    var dueDate = ""
    var reminderDates: [String] = []
}

/// A note of an export, its files left out.
struct EvernoteNote: Sendable {
    var title = ""
    var content = ""
    /// The encoding of a note encrypted as a whole, empty for one that is not.
    var contentEncoding = ""
    var encodingFinding: String?
    var created = ""
    var updated = ""
    var tags: [String] = []
    var attributes: [(name: String, value: String)] = []
    var tasks: [EvernoteTask] = []
    /// Whether the export ended before the note did.
    var isCutShort = false
    /// Whether the note's text was longer than an importer holds, its end left out.
    var isContentCut = false
}

/// What the reader gives, in the order of the file: the pieces of each of a note's files and the file's description after
/// them, then the note.
enum EvernoteItem: Sendable {
    case resourceData([UInt8])
    case resourceEnd(EvernoteResource)
    case note(EvernoteNote)
}

/// Reads an Evernote export item by item.
///
/// The elements are those of Evernote's export format (`en-export`, `note`, `resource`, documented by Evernote). The
/// elements of `task` are not publicly documented: they are read by the names exports show, and any missing one leaves
/// its part out.
struct EvernoteExportReader {
    private var events: XMLEventReader
    private var openElements: [String] = []
    /// The levels opened below the deepest element followed.
    private var depthBeyondLimit = 0
    private var text: [UInt8] = []
    private var note: EvernoteNote?
    private var resource: EvernoteResource?
    private var task: EvernoteTask?
    private var decoder: Base64Decoder?
    private var isDone = false
    /// Whether the file held an `en-export` element at all.
    private(set) var isEvernoteExport = false

    /// The most bytes of text one element is read to.
    static let maximumTextSize = 64 * 1_048_576
    private static let maximumDepth = 32

    init(_ source: any ExportFileReading) {
        events = XMLEventReader(source)
    }

    mutating func next() async throws -> EvernoteItem? {
        guard !isDone else { return nil }
        while let event = try await events.next() {
            switch event {
            case .start(let name, let attributes):
                guard openElements.count < EvernoteExportReader.maximumDepth else {
                    depthBeyondLimit += 1
                    continue
                }
                openElements.append(name)
                text.removeAll(keepingCapacity: text.count < 1_048_576)
                start(name, attributes: attributes)
            case .text(let piece):
                if decoder != nil {
                    let bytes = decoder?.decode(piece) ?? []
                    if !bytes.isEmpty { return .resourceData(bytes) }
                } else if depthBeyondLimit == 0, note != nil, let element = openElements.last, element != "recognition", element != "alternate-data" {
                    if text.count + piece.count <= EvernoteExportReader.maximumTextSize {
                        text.append(contentsOf: piece)
                    } else if element == "content" {
                        note?.isContentCut = true
                    }
                }
            case .end(let name):
                if depthBeyondLimit > 0 {
                    depthBeyondLimit -= 1
                    continue
                }
                guard let index = openElements.lastIndex(of: name) else { continue }
                openElements.removeSubrange(index...)
                if let item = end(name) { return item }
                text.removeAll(keepingCapacity: true)
            }
        }
        isDone = true
        guard var last = note else { return nil }
        // The export ends inside a note: what was read of it is given.
        if openElements.last == "content" { last.content = ExportText(text).text }
        last.isCutShort = true
        note = nil
        return .note(last)
    }

    private mutating func start(_ name: String, attributes: [String: String]) {
        switch name {
        case "en-export": isEvernoteExport = true
        case "note" where note == nil: note = EvernoteNote()
        case "content" where resource == nil && task == nil: note?.contentEncoding = attributes["encoding"] ?? ""
        case "resource" where note != nil: resource = EvernoteResource()
        case "data" where resource != nil: decoder = Base64Decoder()
        case "task" where note != nil: task = EvernoteTask()
        default: break
        }
    }

    private mutating func end(_ name: String) -> EvernoteItem? {
        let parent = openElements.last ?? ""
        if name == "note" {
            defer { note = nil }
            return note.map { .note($0) }
        }
        if name == "resource" {
            defer { resource = nil }
            return resource.map { .resourceEnd($0) }
        }
        if name == "data", let ended = decoder {
            resource?.isComplete = !ended.hasInvalidBytes
            decoder = nil
            return nil
        }
        if name == "task" {
            if let task { note?.tasks.append(task) }
            task = nil
            return nil
        }
        if name == "content", parent == "note" {
            let decoded = ExportText(text)
            note?.content = decoded.text
            note?.encodingFinding = decoded.finding
            return nil
        }
        let value = ExportText(text).text.trimmingSpacesAndLineBreaks()
        if task != nil {
            readTask(name, value: value, parent: parent)
        } else if resource != nil {
            if name == "mime" { resource?.mediaType = value }
            if name == "file-name" { resource?.fileName = value }
        } else if parent == "note" {
            switch name {
            case "title": note?.title = value
            case "created": note?.created = value
            case "updated": note?.updated = value
            case "tag": if !value.isEmpty { note?.tags.append(value) }
            default: break
            }
        } else if parent == "note-attributes", !value.isEmpty {
            note?.attributes.append((name, value))
        }
        return nil
    }

    private mutating func readTask(_ name: String, value: String, parent: String) {
        switch name {
        case "title" where parent == "task": task?.title = value
        case "taskStatus": task?.isDone = value == "completed"
        case "taskFlag": task?.isFlagged = value == "true" || value == "1"
        case "sortWeight": task?.sortWeight = value
        case "taskGroupNoteLevelID": task?.group = value
        case "dueDate": task?.dueDate = value
        case "reminderDate": if !value.isEmpty { task?.reminderDates.append(value) }
        default: break
        }
    }
}
