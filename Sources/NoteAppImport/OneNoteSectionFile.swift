/**
 * File: OneNoteSectionFile.swift
 * ------------------------------
 * Layer: Note apps
 * Description: A section file of OneNote (`.one`) as the objects it holds, whichever of its two forms it is in: the
 *              revision store OneNote writes on a disk, or the package it is downloaded in.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore

/// An object of a section.
struct OneNoteObject: Sendable {
    enum Content: Sendable {
        /// Declared without anything in it.
        case none
        /// Its properties in a revision store, the GUIDs of its references in the table at this place of the object space.
        case properties(OneNoteRange, table: Int)
        /// Its references and its properties in a package.
        case packaged(OneNoteRange)
        /// It is a file.
        case file(OneNoteStoredFile)
    }

    /// What it is, its JCID.
    var kind: UInt32
    var content: Content
}

/// Where a picture, recording or attached file of a section is.
enum OneNoteStoredFile: Hashable, Sendable {
    /// In the section's file, its bytes as they are.
    case inside(OneNoteRange)
    /// In the folder of files beside the section's file, by its name.
    case beside(String)
    /// Nowhere, and why.
    case missing(String)
}

/// The current state of an object space: a page, or the section itself.
struct OneNoteObjectSpace: Sendable {
    /// The object each role is taken by (MS-ONE 2.1.8).
    var roots: [UInt32: OneNoteIdentifier] = [:]
    var objects: [OneNoteIdentifier: OneNoteObject] = [:]
    /// The tables of GUIDs the references of its objects are looked up in, by the place each GUID has in its table.
    var tables: [[UInt32: OneNoteGUID]] = []
    /// Whether it is encrypted with a password.
    var isEncrypted = false

    static let contentRole: UInt32 = 1
    static let metadataRole: UInt32 = 2
}

/// A section's file. Its objects are found when it is opened or when the space they are in is asked for, and read one by one.
struct OneNoteSectionFile: Sendable {
    /// What the start of a file says it is.
    enum Kind: Equatable, Sendable {
        case section
        /// The list of a notebook's sections, `.onetoc2`.
        case tableOfContents
    }

    private enum Form: Sendable {
        case store(OneNoteRevisionStore)
        case package(OneNotePackage)
    }

    private var form: Form
    private var source: OneNoteSource

    static let sectionType = OneNoteGUID(0x7B5C_52E4, 0xD88C, 0x4DA7, 0xAEB1_5378_D029_96D3)
    static let tableOfContentsType = OneNoteGUID(0x43FF_2FA1, 0xEFD9, 0x4C76, 0x9EE2_10EA_5722_765F)
    static let storeFormat = OneNoteGUID(0x109A_DD3F, 0x911B, 0x49F5, 0xA5D0_1791_EDC8_AED8)
    static let packageFormat = OneNoteGUID(0x638D_E92F, 0xA6D4, 0x4BC1, 0x9A36_B3FC_2511_A5B7)
    /// How many bytes at the start of a file tell what it is.
    static let recognisedByteCount = 128

    /// What a file that starts with `bytes` is, by the GUIDs of its header (MS-ONESTORE 2.3.1 and 2.8.1). A package says
    /// that it is a section whatever it holds, and tells the two apart by the schema after its storage index.
    static func kind(ofFileStartingWith bytes: [UInt8]) -> Kind? {
        var reader = OneNoteByteReader(bytes)
        guard let type = try? reader.guid(), (try? reader.skip(32)) != nil, let format = try? reader.guid() else { return nil }
        guard type == sectionType || type == tableOfContentsType, format == storeFormat || format == packageFormat else { return nil }
        if format == packageFormat, let start = try? OneNotePackage.start(of: bytes), start.schema == OneNotePackage.tableOfContentsSchema { return .tableOfContents }
        return type == sectionType ? .section : .tableOfContents
    }

    /// Opens the section in `base`.
    static func open(_ base: any RandomAccessSource) async throws -> OneNoteSectionFile {
        var source = OneNoteSource(base)
        let start = try await readExactly(from: base, at: 0, count: Int(min(UInt64(recognisedByteCount), base.size)))
        guard kind(ofFileStartingWith: start) == .section else { throw ReportedError("it does not start as a section of OneNote does") }
        var reader = OneNoteByteReader(start)
        try reader.skip(48)
        if try reader.guid() == storeFormat {
            let store = try await OneNoteRevisionStore.open(&source)
            return OneNoteSectionFile(form: .store(store), source: source)
        }
        let package = try await OneNotePackage.open(&source)
        return OneNoteSectionFile(form: .package(package), source: source)
    }

    /// The file's bytes, for the copies of the files in it.
    var base: any RandomAccessSource {
        source.base
    }

    /// The object space of the section itself.
    var rootSpace: OneNoteIdentifier {
        switch form {
        case .store(let store): return store.rootSpace
        case .package(let package): return package.rootSpace
        }
    }

    /// What could not be read of the file, for the report.
    var problems: [String] {
        switch form {
        case .store(let store): return store.problems
        case .package(let package): return package.problems
        }
    }

    /// The current state of the object space `identifier`, `nil` when the file does not hold it.
    mutating func objectSpace(_ identifier: OneNoteIdentifier) async throws -> OneNoteObjectSpace? {
        switch form {
        case .store(var store):
            defer { form = .store(store) }
            return try await store.objectSpace(identifier, in: &source)
        case .package(var package):
            defer { form = .package(package) }
            return try await package.objectSpace(identifier, in: &source)
        }
    }

    /// The properties of `object`, one of `space`.
    mutating func properties(of object: OneNoteObject, in space: OneNoteObjectSpace) async throws -> OneNotePropertySet {
        switch object.content {
        case .none, .file: return OneNotePropertySet()
        case .packaged(let range): return try OneNotePackage.properties(in: try await source.bytes(range))
        case .properties(let range, let table):
            let guids = space.tables.indices.contains(table) ? space.tables[table] : [:]
            func resolve(_ references: [UInt32]) -> [OneNoteIdentifier] {
                references.map { OneNoteRevisionStore.identifier($0, table: guids) }
            }
            return try OneNoteObjectData.properties(in: try await source.bytes(range), objects: resolve, spaces: resolve)
        }
    }
}
