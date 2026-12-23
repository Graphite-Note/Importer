/**
 * File: AirtableAPIImporter.swift
 * -------------------------------
 * Layer: Note apps
 * Description: Imports the bases an Airtable token reaches through Airtable's Web API: a folder for each base, for each of
 *              its tables a base file over a note for each record, attachments downloaded while their record is written,
 *              links between records as wiki links, and the import report.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore

/// How an import through Airtable's API runs.
public struct AirtableAPIImportOptions: Sendable {
    /// The vault folder the import writes in, made when missing.
    public var destinationFolder: VaultPath
    /// The import's day (`2026-12-23`), for the report.
    public var importDate: String
    /// The bases to import, by identifier. Empty: every base the token reaches.
    public var baseIdentifiers: [String]
    /// The tables to import, by identifier. Empty: every table of those bases.
    public var tableIdentifiers: [String]
    /// The name of the report note, without extension: "Airtable import report" when `nil`.
    public var reportName: String?
    /// The seconds the person's time zone is ahead of UTC at a moment. Airtable gives its times in UTC, which they are
    /// written in without it, as the report then says.
    public var secondsAheadOfUTC: (@Sendable (_ secondsSince1970: Int64) -> Int)?
    /// Called after each record with the records done and the records in all.
    public var progress: (@Sendable (_ done: Int, _ total: Int) -> Void)?

    public init(destinationFolder: VaultPath, importDate: String, baseIdentifiers: [String] = [], tableIdentifiers: [String] = [],
                reportName: String? = nil, secondsAheadOfUTC: (@Sendable (Int64) -> Int)? = nil, progress: (@Sendable (Int, Int) -> Void)? = nil) {
        self.destinationFolder = destinationFolder
        self.importDate = importDate
        self.baseIdentifiers = baseIdentifiers
        self.tableIdentifiers = tableIdentifiers
        self.reportName = reportName
        self.secondsAheadOfUTC = secondsAheadOfUTC
        self.progress = progress
    }
}

/// What an import through Airtable's API did.
public struct AirtableAPIImportResult: Sendable {
    /// The report, as written in the vault.
    public var report: ImportReport
    public var reportPath: VaultPath
    /// The type given to each property of the imported notes.
    public var propertyTypes: [String: PropertyType]
    /// Whether the import stopped early because its task was cancelled.
    public var wasCancelled: Bool
    /// Why the import stopped before its end other than by cancelling (a revoked token, Airtable unreachable, the month's
    /// calls used up).
    public var stoppedBecause: String?
}

/// Imports through Airtable's API.
public enum AirtableAPIImporter {
    /// The property that keeps a record's identifier.
    static let identifierProperty = "airtable-id"

    /// Imports the bases of `client`'s token, or those of `options`, into `destination`.
    ///
    /// Nothing is written until every base's tables and records are known. An error before that (`AirtableAPIError`, or the
    /// task cancelled) is thrown. A later one ends the import with what was written and a report that says why.
    public static func importBases(client: AirtableAPIClient, into destination: any ImportDestination,
                                   options: AirtableAPIImportOptions) async throws -> AirtableAPIImportResult {
        let appOptions = AppImportOptions(destinationFolder: options.destinationFolder, exportName: "Airtable's API", importDate: options.importDate,
                                          reportName: options.reportName, secondsAheadOfUTC: options.secondsAheadOfUTC)
        let session = try await ImportSession(format: "Airtable", tree: ExportFileTree(files: [], skippedEntries: []), destination: destination,
                                              options: appOptions)
        var run = AirtableAPIImportRun(client: client, options: options, session: session)
        return try await run.run()
    }
}

/// A base to import, its places taken.
private struct PlannedBase {
    var base: AirtableBase
    var tables: [PlannedTable] = []
    /// The base's records, by identifier. A copy of a base has the identifiers of the original, so each base has its own.
    var records: [String: PlannedRecord] = [:]
}

private struct PlannedTable {
    var table: AirtableTable
    /// The base file, and the folder of the records' notes.
    var path: VaultPath
    var folder: VaultPath
    var recordCount = 0
    /// Whether a record's note is not named by its whole title.
    var showsTitles = false
}

private struct PlannedRecord {
    var path: VaultPath
    var title: String
}

/// One import through the API, from the list of bases to the report.
private struct AirtableAPIImportRun {
    /// The most bytes of an attachment held at once.
    private static let pieceSize = 8 * 1_048_576

    let client: AirtableAPIClient
    let options: AirtableAPIImportOptions
    var session: ImportSession
    var reader = AirtableCellReader()
    var doneCount = 0
    var totalCount = 0

    init(client: AirtableAPIClient, options: AirtableAPIImportOptions, session: ImportSession) {
        self.client = client
        self.options = options
        self.session = session
    }

    mutating func run() async throws -> AirtableAPIImportResult {
        let bases = try await plan()
        for base in bases {
            for table in base.tables { totalCount += table.recordCount }
        }
        var stoppedBecause: String?
        for base in bases where stoppedBecause == nil && !session.isCancelled() {
            stoppedBecause = await write(base)
        }
        if bases.contains(where: { !$0.tables.isEmpty }) { reportWhatIsNotGiven() }
        if let stoppedBecause {
            session.record(.failed, at: nil, "the import ended early, so the tables and records not listed here were not imported: \(stoppedBecause)")
        }
        let result = try await session.finish()
        return AirtableAPIImportResult(report: result.report, reportPath: result.reportPath, propertyTypes: result.propertyTypes,
                                       wasCancelled: result.wasCancelled, stoppedBecause: stoppedBecause)
    }

    /// What Airtable's API gives of no base, said once.
    private mutating func reportWhatIsNotGiven() {
        session.record(.simplified, at: nil, "Airtable's API gives the names and types of the views and the fields a grid shows, but no view's filters, sorts, "
            + "groups, colors or column widths: every view shows every record of its table")
        session.record(.simplified, at: nil, "links between records, computed values and choices are written as they were when imported: a link changed in one "
            + "note does not change the note it leads to, and the colors of choices are not kept")
        session.record(.leftOut, at: nil, "Airtable's API gives no interfaces, automations, extensions or history of changes")
    }

    // MARK: Plan

    /// Finds the bases, their tables and the title of every record, and gives each its place, so that every link is
    /// written knowing where it leads.
    private mutating func plan() async throws -> [PlannedBase] {
        var bases = try await client.bases()
        if !options.baseIdentifiers.isEmpty {
            for identifier in options.baseIdentifiers where !bases.contains(where: { $0.identifier == identifier }) {
                session.record(.leftOut, at: nil, "the base \(identifier) was not imported: the token does not reach it")
            }
            bases = bases.filter { options.baseIdentifiers.contains($0.identifier) }
        }
        if bases.isEmpty { session.record(.leftOut, at: nil, "the token reaches no base to import: on Airtable's page for the token, add the bases to it") }

        var planned: [PlannedBase] = []
        for base in bases {
            var tables: [AirtableTable]
            do {
                tables = try await client.tables(ofBase: base.identifier)
            } catch let error as AirtableAPIError where !error.endsImport {
                session.record(.leftOut, at: nil, "the base “\(base.name)” was not imported: \(error.description)")
                continue
            }
            if !options.tableIdentifiers.isEmpty { tables = tables.filter { options.tableIdentifiers.contains($0.identifier) } }
            guard !tables.isEmpty else {
                // A base none of whose tables was chosen is not one the person expects.
                if options.tableIdentifiers.isEmpty { session.record(.leftOut, at: nil, "the base “\(base.name)” has no table") }
                continue
            }
            var plannedBase = PlannedBase(base: base)
            let folder = try await session.claimFolder(named: base.name, in: session.root)
            for table in tables {
                do {
                    try await plan(table, in: folder, of: &plannedBase)
                } catch let error as AirtableAPIError where !error.endsImport {
                    session.record(.failed, at: nil, "the table “\(table.name)” of “\(base.name)” was not imported: \(error.description)")
                }
            }
            planned.append(plannedBase)
        }
        return planned
    }

    /// Takes the places of `table` and of its records, from the cells of the primary field alone.
    private mutating func plan(_ table: AirtableTable, in folder: VaultPath, of base: inout PlannedBase) async throws {
        var planned = PlannedTable(table: table, path: try await session.claimBase(named: table.name, in: folder),
                                   folder: try await session.claimFolder(named: table.name, in: folder))
        var records: [String: PlannedRecord] = [:]
        var pages = AirtableRecordPages(client: client, base: base.base.identifier, table: table.identifier,
                                        fields: table.primaryField.map { [$0.identifier] } ?? [])
        while let page = try await pages.next() {
            for json in page {
                guard let identifier = AirtableIdentifier.read(json["id"]), records[identifier] == nil else { continue }
                let record = try await place(identifier, json: json, in: planned)
                if ImportSession.titleKept(record.title, besideNoteAt: record.path) != nil { planned.showsTitles = true }
                records[identifier] = record
            }
        }
        // What the titles could not hold is found again when the records are written, and reported then.
        reader.findings = ReaderFindings()
        planned.recordCount = records.count
        base.records.merge(records) { first, _ in first }
        base.tables.append(planned)
    }

    /// Takes the place of the record `json`.
    private mutating func place(_ identifier: String, json: JSONValue, in table: PlannedTable) async throws -> PlannedRecord {
        var title = ""
        if let field = table.table.primaryField, let cell = json["fields"]?[field.identifier] {
            title = reader.title(cell, of: field, session: &session).trimmingSpacesAndLineBreaks()
        }
        if title.isEmpty { title = VaultFileName.untitledStem }
        return PlannedRecord(path: try await session.claimNote(titled: title, in: table.folder), title: title)
    }

    // MARK: Writing

    /// Writes the tables of `base` and gives the reason the whole import must stop, `nil` when it goes on.
    private mutating func write(_ base: PlannedBase) async -> String? {
        reader.attachmentLinks = [:]
        reader.recordLinks = [:]
        for (identifier, record) in base.records { reader.recordLinks[identifier] = link(to: record) }
        for table in base.tables where !session.isCancelled() {
            reader.findings = ReaderFindings()
            var stoppedBecause: String?
            do {
                try await write(table, of: base)
            } catch let error as AirtableAPIError {
                if error.endsImport { stoppedBecause = error.description }
                session.record(.failed, at: table.path, error.endsImport ? "the import stopped in this table: \(error.description)"
                    : "not every record of “\(table.table.name)” could be imported: \(error.description)")
            } catch is CancellationError {
                session.wasCancelled = true
            } catch {
                session.record(.failed, at: table.path, "“\(table.table.name)” could not be imported: \(ImportReport.text(describing: error)).")
            }
            session.record(reader.findings, at: table.path)
            if let stoppedBecause { return stoppedBecause }
        }
        return nil
    }

    /// The wiki link to a record's note, showing the record's title where the note is named otherwise.
    private func link(to record: PlannedRecord) -> String {
        let target = session.linkTarget(of: record.path)
        // The characters that would end the link or its text.
        let title = record.title.split(whereSeparator: { $0.isWhitespace || $0 == "[" || $0 == "]" || $0 == "|" }).joined(separator: " ")
        return title.isEmpty || title == target ? "[[\(target)]]" : "[[\(target)|\(title)]]"
    }

    private mutating func write(_ planned: PlannedTable, of base: PlannedBase) async throws {
        let table = planned.table
        let file = AirtableBaseWriter.base(of: table, folder: planned.folder, showsTitles: planned.showsTitles, findings: &reader.findings)
        try await session.writeBase(file, at: planned.path)
        // A table without records has its folder too, which its base names.
        try await session.destination.createFolder(at: planned.folder)
        reportFields(of: table)
        for field in table.otherFields where field.identifier != table.bodyField?.identifier {
            if let type = field.propertyType { session.assign(field.propertyName, type, at: planned.path) }
        }

        var written: Set<String> = []
        var goneCount = planned.recordCount
        var commentedCount = 0
        var pages = AirtableRecordPages(client: client, base: base.base.identifier, table: table.identifier)
        while let page = try await pages.next() {
            for json in page {
                if session.isCancelled() { return }
                guard let identifier = AirtableIdentifier.read(json["id"]) else {
                    reader.findings.add(.failed, "a record without an identifier was left out")
                    continue
                }
                guard written.insert(identifier).inserted else { continue }
                let record: PlannedRecord
                if let known = base.records[identifier] {
                    record = known
                    goneCount -= 1
                } else {
                    // Made in Airtable since the records were listed.
                    record = try await place(identifier, json: json, in: planned)
                }
                if (json["commentCount"]?.integer ?? 0) > 0 { commentedCount += 1 }
                do {
                    try await write(record, identifier: identifier, json: json, table: planned, of: base)
                } catch let error as AirtableAPIError {
                    throw error
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    session.record(.failed, at: record.path, "the note could not be written: \(ImportReport.text(describing: error)).")
                }
                doneCount += 1
                options.progress?(doneCount, max(totalCount, doneCount))
            }
        }
        if goneCount > 0 {
            reader.findings.add(.leftOut, "\(counted(goneCount, "record")) deleted in Airtable during the import, so links to them lead to no note")
        }
        if commentedCount > 0 { reader.findings.add(.leftOut, "the comments on \(counted(commentedCount, "record")) were left out") }
    }

    private mutating func write(_ record: PlannedRecord, identifier: String, json: JSONValue, table: PlannedTable, of base: PlannedBase) async throws {
        var cells: [String: JSONValue] = [:]
        for member in json["fields"]?.members ?? [] { cells[member.key] = member.value }
        for field in table.table.fields {
            for attachment in cells[field.identifier].map({ AirtableAttachment.all(in: $0) }) ?? [] where reader.attachmentLinks[attachment.key] == nil {
                try await download(attachment, of: record, identifier: identifier, table: table, base: base)
            }
        }

        var frontMatter = FrontMatter()
        frontMatter.set(AirtableAPIImporter.identifierProperty, to: .text(identifier))
        ImportSession.keepTitle(record.title, of: record.path, in: &frontMatter)
        let bodyField = table.table.bodyField
        var body = ""
        for (index, field) in table.table.fields.enumerated() {
            // The title names the note. A number or a date is kept as one too, to sort and count by.
            if index == table.table.primaryFieldIndex, field.propertyType == .text || field.propertyType == nil {
                // Read again for its findings, such as a formula that failed.
                if let cell = cells[field.identifier] { _ = reader.title(cell, of: field, session: &session) }
                continue
            }
            guard let cell = cells[field.identifier] else {
                // Airtable gives no cell for a box that is not checked.
                if field.type == "checkbox" { frontMatter.set(field.propertyName, to: .checkbox(false)) }
                continue
            }
            if field.identifier == bodyField?.identifier, let text = cell.string {
                body = field.type == "richText" ? AirtableText.markdown(ofRichText: text) : AirtableText.markdown(ofPlainText: text)
            } else if let value = reader.property(cell, of: field, session: &session) {
                frontMatter.set(field.propertyName, to: value)
            }
        }
        try await session.writeNote(frontMatter, body: body, at: record.path)
    }

    // MARK: Attachments

    /// Copies an attachment into the folder `Attachments` beside the table's notes, piece by piece. One that cannot be
    /// downloaded is reported and stays its name.
    private mutating func download(_ attachment: AirtableAttachment, of record: PlannedRecord, identifier: String, table: PlannedTable,
                                   base: PlannedBase) async throws {
        guard ["https", "http"].contains(WebAddress(attachment.url)?.scheme ?? "") else {
            session.record(.failed, at: record.path, "the attachment \(attachment.name) has no web address to download it from")
            return
        }
        var writer: (any ImportFileWriting)?
        do {
            var (piece, next) = try await firstPiece(of: attachment, identifier: identifier, table: table, base: base)
            let path = try await session.claimAttachment(named: attachment.name, in: table.folder.appending("Attachments"))
            let started = try await session.startAttachment(at: path)
            writer = started
            try await started.append(piece)
            while let start = next.start {
                (piece, next.start) = try await client.piece(ofFileAt: next.url, from: start, pieceSize: AirtableAPIImportRun.pieceSize)
                try await started.append(piece)
            }
            writer = nil
            try await session.finishAttachment(started, at: path)
            reader.attachmentLinks[attachment.key] = "[[\(path.description)]]"
        } catch is CancellationError {
            await AirtableAPIImportRun.close(writer)
            throw CancellationError()
        } catch let error as AirtableAPIError {
            await AirtableAPIImportRun.close(writer)
            if error.endsImport { throw error }
            session.record(.failed, at: record.path, AirtableAPIImportRun.failure(of: attachment, isPartial: writer != nil, reason: error.description))
        } catch {
            await AirtableAPIImportRun.close(writer)
            session.record(.failed, at: record.path, AirtableAPIImportRun.failure(of: attachment, isPartial: writer != nil,
                                                                                  reason: ImportReport.text(describing: error)))
        }
    }

    private static func failure(of attachment: AirtableAttachment, isPartial: Bool, reason: String) -> String {
        "the attachment \(attachment.name) could not be downloaded\(isPartial ? " whole" : ""): \(reason)"
    }

    /// Ends the file of a download that failed.
    private static func close(_ writer: (any ImportFileWriting)?) async {
        do {
            try await writer?.close()
        } catch {
            // The download has failed already, which is what the report says.
        }
    }

    /// The first piece of an attachment, and where the next one is. Airtable's address of a file holds for about two hours:
    /// one refused is asked for again with its record.
    private func firstPiece(of attachment: AirtableAttachment, identifier: String, table: PlannedTable,
                            base: PlannedBase) async throws -> (bytes: [UInt8], next: (url: String, start: Int?)) {
        do {
            let piece = try await client.piece(ofFileAt: attachment.url, from: 0, pieceSize: AirtableAPIImportRun.pieceSize)
            return (piece.bytes, (attachment.url, piece.next))
        } catch let error as AirtableAPIError {
            guard case .refused = error else { throw error }
            let record = try await client.record(identifier, ofTable: table.table.identifier, inBase: base.base.identifier)
            for (_, cell) in record["fields"]?.members ?? [] {
                for fresh in AirtableAttachment.all(in: cell) where fresh.key == attachment.key && fresh.url != attachment.url {
                    guard WebAddress(fresh.url)?.scheme == "https" else { continue }
                    let piece = try await client.piece(ofFileAt: fresh.url, from: 0, pieceSize: AirtableAPIImportRun.pieceSize)
                    return (piece.bytes, (fresh.url, piece.next))
                }
            }
            throw error
        }
    }

    // MARK: Fields

    /// Says what the types of a table's fields lose as properties.
    private mutating func reportFields(of table: AirtableTable) {
        func add(_ severity: ImportReport.Severity, _ message: String) { reader.findings.add(severity, message) }
        for field in table.fields {
            let name = field.name
            switch field.type {
            case "currency":
                let symbol = field.options["symbol"]?.string ?? ""
                add(.simplified, "the amounts of “\(name)” are numbers without their currency" + (symbol.isEmpty ? "" : ", \(symbol)"))
            case "percent": add(.simplified, "the percentages of “\(name)” are fractions, 0.5 for 50%")
            case "duration": add(.simplified, "the durations of “\(name)” are numbers of seconds")
            case "rating": add(.simplified, "the ratings of “\(name)” are numbers" + (field.options["max"]?.integer.map { ", at most \($0)" } ?? ""))
            case "formula", "rollup", "count":
                add(.simplified, "the \(field.type) “\(name)” was written as its value when imported, which does not follow later changes")
            case "multipleLookupValues":
                add(.simplified, "the lookup “\(name)” was written as its values when imported, which do not follow later changes")
            case "aiText": add(.simplified, "the generated text of “\(name)” was written as it was when imported")
            case "button": add(.simplified, "the button “\(name)” was written as the address it opens")
            case "barcode": add(.simplified, "the barcodes of “\(name)” are text, without the kind of code they are")
            case "richText" where field.identifier != table.bodyField?.identifier && table.primaryField?.identifier != field.identifier:
                add(.simplified, "“\(name)” is one of several rich texts, so it is a property, which shows its Markdown as written")
            default:
                if field.kind == .unknown {
                    add(.simplified, "“\(name)” is of a type the importer does not know (\(field.type)): its values were written as they are")
                }
            }
            if ["dateTime", "createdTime", "lastModifiedTime"].contains(field.type),
                let zone = (field.options["timeZone"] ?? field.options["result"]?["options"]?["timeZone"])?.string, !["client", "utc", "UTC"].contains(zone)
            {
                add(.simplified, "Airtable shows the times of “\(name)” in the time zone \(zone), which a property does not hold")
            }
        }
        if let body = table.bodyField { add(.simplified, "“\(body.name)” is the notes' text, not a column of the base") }
        let descriptionCount = table.fields.filter { $0.hasDescription }.count + (table.hasDescription ? 1 : 0)
        if descriptionCount > 0 {
            add(.leftOut, "the descriptions of the table and its fields (\(descriptionCount)) were left out, as a base has no place for them")
        }
    }
}
