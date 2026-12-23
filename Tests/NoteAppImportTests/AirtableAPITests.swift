/**
 * File: AirtableAPITests.swift
 * ----------------------------
 * Layer: Tests
 * Description: Airtable's Web API without a network: the client's rate, waits and errors, a whole import of a made-up
 *              account compared with the vault expected of it, an import stopped, cancelled or changed under way, and
 *              answers no Airtable should give.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import Foundation
import ImporterCore
import ImporterFileSystem
import ImporterTestSupport
@testable import NoteAppImport
import NotionImport
import Testing

private func airtableOptions(into folder: String = "Airtable", secondsAhead: Int? = 3_600) -> AirtableAPIImportOptions {
    var options = AirtableAPIImportOptions(destinationFolder: VaultPath(components: [folder])!, importDate: "2026-12-23")
    if let secondsAhead { options.secondsAheadOfUTC = { _ in secondsAhead } }
    return options
}

/// The import of what `answer` serves into `vault`, with the requests it sent.
private func importAirtable(into vault: TemporaryVault, options: AirtableAPIImportOptions = airtableOptions(), policy: AirtableRequestPolicy = AirtableRequestPolicy(),
                            answer: @escaping @Sendable (AirtableRequest, Int) async throws -> AirtableResponse) async throws
    -> (result: AirtableAPIImportResult, requests: [AirtableRequest]) {
    let clock = VirtualClock()
    let transport = ScriptedAirtable(clock: clock, answer: answer)
    let client = AirtableAPIClient(transport: transport, clock: clock, policy: policy)
    let result = try await AirtableAPIImporter.importBases(client: client, into: FolderImportDestination(vaultFolder: vault.folder), options: options)
    return (result, await transport.requests.map { $0.request })
}

extension AirtableAPIImportResult {
    fileprivate func reports(_ text: String) -> Bool {
        report.findings.contains { $0.message.contains(text) }
    }
}

@Suite("Airtable's Web API")
struct AirtableAPITests {
    // MARK: The client

    @Test("Requests keep to five a second, the token is asked for on the API's own address alone")
    func rate() async throws {
        let clock = VirtualClock()
        let transport = ScriptedAirtable(clock: clock) { _, _ in jsonAnswer(200, #"{"bases":[]}"#) }
        let client = AirtableAPIClient(transport: transport, clock: clock)
        for _ in 0..<11 { _ = try await client.bases() }
        _ = try await client.piece(ofFileAt: "https://files.example.com/a.png", from: 0, pieceSize: 10)
        let requests = await transport.requests
        #expect(requests.prefix(11).map { $0.at } == (0..<11).map { Int64($0 * 200) })
        #expect(requests.allSatisfy { $0.request.isAirtableAPI == $0.request.url.hasPrefix("https://api.airtable.com/v0/") })
        #expect(requests.last?.request.isAirtableAPI == false)
    }

    @Test("A 429 waits thirty seconds or as long as Retry-After says, a 5xx and a lost network wait longer each time")
    func retries() async throws {
        let clock = VirtualClock()
        let transport = ScriptedAirtable(clock: clock) { _, count in
            switch count {
            case 0: return jsonAnswer(429, #"{"errors":[{"error":"RATE_LIMIT_REACHED","message":"Rate limit exceeded."}]}"#)
            case 1: return jsonAnswer(502, "<html>bad gateway</html>")
            case 2: throw URLError(.notConnectedToInternet)
            case 3: return AirtableResponse(status: 429, headers: [AirtableHeader(name: "retry-after", value: "7")], body: [])
            case 4: return jsonAnswer(503, "")
            default: return jsonAnswer(200, #"{"bases":[{"id":"app1","name":"One"}]}"#)
            }
        }
        let client = AirtableAPIClient(transport: transport, clock: clock)
        #expect(try await client.bases().map { $0.name } == ["One"])
        #expect(await clock.waits == [30_000, 1_000, 2_000, 7_000, 4_000])
        #expect(await client.retriedRequestCount == 5)
    }

    @Test("Each refusal is told apart: the token, the access, the month's calls, Airtable away, and a wait no import outlasts")
    func refusals() async throws {
        func failure(_ status: Int, _ body: String, headers: [AirtableHeader] = []) async -> (error: AirtableAPIError?, count: Int) {
            let clock = VirtualClock()
            let transport = ScriptedAirtable(clock: clock) { _, _ in jsonAnswer(status, body, headers: headers) }
            do {
                _ = try await AirtableAPIClient(transport: transport, clock: clock).bases()
                return (nil, 0)
            } catch {
                return (error as? AirtableAPIError, await transport.requests.count)
            }
        }
        #expect(await failure(401, #"{"error":{"type":"AUTHENTICATION_REQUIRED","message":"Authentication required"}}"#) == (.unauthorized("Authentication required"), 1))
        #expect(await failure(403, #"{"error":{"type":"INVALID_PERMISSIONS","message":"No."}}"#) == (.notAllowed("No."), 1))
        #expect(await failure(404, #"{"error":"NOT_FOUND"}"#) == (.notAllowed("NOT_FOUND"), 1))
        #expect(await failure(429, #"{"errors":[{"error":"PUBLIC_API_BILLING_LIMIT_EXCEEDED","message":"Limit."}]}"#) == (.monthlyLimitReached("Limit."), 1))
        #expect(await failure(422, #"{"error":{"type":"INVALID_REQUEST","message":"Bad."}}"#) == (.refused(status: 422, type: "INVALID_REQUEST", message: "Bad."), 1))
        #expect(await failure(200, "[1,") == (.unreadableAnswer("status 200, 3 bytes"), 1))
        #expect(await failure(503, "").error == .unavailable("Airtable answered 503"))
        let endless = await failure(429, "", headers: [AirtableHeader(name: "Retry-After", value: "9223372036854775807")])
        #expect(endless == (.unavailable("Airtable asked to slow down (429)"), 1))
    }

    @Test("Records are read page after page, from the start again when Airtable drops the list's place, and never in a circle")
    func recordPages() async throws {
        let clock = VirtualClock()
        let transport = ScriptedAirtable(clock: clock) { request, count in
            switch count {
            case 0, 2: return jsonAnswer(200, #"{"records":[{"id":"rec1"}],"offset":"itr/1 a"}"#)
            case 1: return jsonAnswer(422, #"{"error":"LIST_RECORDS_ITERATOR_NOT_AVAILABLE"}"#)
            default: return jsonAnswer(200, #"{"records":[{"id":"rec2"}]}"#)
            }
        }
        var pages = AirtableRecordPages(client: AirtableAPIClient(transport: transport, clock: clock), base: "app1", table: "tbl1", fields: ["fld1"])
        var identifiers: [String] = []
        while let page = try await pages.next() { identifiers += page.compactMap { $0["id"]?.string } }
        #expect(identifiers == ["rec1", "rec1", "rec2"])
        #expect(await transport.requests.map { parts(of: $0.request).query["offset"] } == [nil, "itr/1 a", nil, "itr/1 a"])
        #expect(await transport.requests[0].request.url
            == "https://api.airtable.com/v0/app1/tbl1?pageSize=100&returnFieldsByFieldId=true&fields%5B%5D=fld1")

        let circling = ScriptedAirtable(clock: clock) { _, _ in jsonAnswer(200, #"{"records":[],"offset":"same"}"#) }
        var circle = AirtableRecordPages(client: AirtableAPIClient(transport: circling, clock: clock), base: "app1", table: "tbl1")
        await #expect(throws: AirtableAPIError.unreadableAnswer("the same page of records twice")) { while try await circle.next() != nil {} }

        let forgetful = ScriptedAirtable(clock: clock) { request, _ in
            parts(of: request).query["offset"] == nil ? jsonAnswer(200, #"{"records":[],"offset":"a"}"#) : jsonAnswer(422, #"{"error":"LIST_RECORDS_ITERATOR_NOT_AVAILABLE"}"#)
        }
        var forgotten = AirtableRecordPages(client: AirtableAPIClient(transport: forgetful, clock: clock), base: "app1", table: "tbl1")
        await #expect(throws: AirtableAPIError.self) { while try await forgotten.next() != nil {} }
        #expect(await forgetful.requests.count == 12)
    }

    @Test("A file is downloaded in ranges, and a server that ignores ranges gives nothing twice")
    func ranges() async throws {
        let clock = VirtualClock()
        let file = (0..<25).map { UInt8($0) }
        let transport = ScriptedAirtable(clock: clock) { request, count in
            let bounds = (request.headers.first?.value ?? "").dropFirst("bytes=".count).split(separator: "-").compactMap { Int($0) }
            if count == 2 { return AirtableResponse(status: 200, body: file) }
            let end = min(bounds[1], file.count - 1)
            return AirtableResponse(status: 206, headers: [AirtableHeader(name: "Content-Range", value: "bytes \(bounds[0])-\(end)/25")], body: Array(file[bounds[0]...end]))
        }
        let client = AirtableAPIClient(transport: transport, clock: clock)
        var received: [UInt8] = []
        var start: Int? = 0
        while let from = start {
            let piece = try await client.piece(ofFileAt: "https://files.example.com/a", from: from, pieceSize: 10)
            received += piece.bytes
            start = piece.next
        }
        #expect(received == file)
    }

    // MARK: Whole imports

    @Test("The made-up account imports as the expected vault, file by file")
    func wholeImport() async throws {
        let account = try FakeAirtable.fixture()
        let vault = try TemporaryVault()
        defer { vault.remove() }
        let steps = ProgressSteps()
        var options = airtableOptions()
        options.progress = { done, total in steps.add(done, total) }
        let (result, requests) = try await importAirtable(into: vault, options: options) { request, _ in account.answer(request) }
        try compareWithExpected(vault, of: "Airtable")
        #expect(result.stoppedBecause == nil && !result.wasCancelled)
        #expect(steps.all == (1...9).map { "\($0)/9" })
        // The token goes to the API alone, and each file is downloaded once.
        #expect(requests.allSatisfy { $0.isAirtableAPI == $0.url.hasPrefix(AirtableAPIClient.baseAddress) })
        let files = requests.filter { !$0.isAirtableAPI }.map { $0.url }
        #expect(files.count == 5 && Set(files).count == 5)
    }

    @Test("The bases and tables chosen are imported alone, and links that leave them are reported")
    func chosen() async throws {
        let account = try FakeAirtable.fixture()
        let vault = try TemporaryVault()
        defer { vault.remove() }
        var options = airtableOptions()
        options.baseIdentifiers = ["app00000000000001", "app00000000000009"]
        options.tableIdentifiers = ["tbl00000000000002"]
        let (result, _) = try await importAirtable(into: vault, options: options) { request, _ in account.answer(request) }
        #expect(vault.exists("Airtable/Garden 2026/Beds/North bed 2.md"))
        #expect(!vault.exists("Airtable/Garden 2026/Plants.base"))
        #expect(result.reports("a link of “Plants” to a record the import does not hold was left out (3 times)"))
        #expect(result.reports("the base app00000000000009 was not imported"))
    }

    @Test("A token refused, or the month's calls used up, before anything is known writes nothing; later it ends the import with a report")
    func stopped() async throws {
        let account = try FakeAirtable.fixture()
        let empty = try TemporaryVault()
        defer { empty.remove() }
        await #expect(throws: AirtableAPIError.unauthorized("Bad token")) {
            try await importAirtable(into: empty) { _, _ in jsonAnswer(401, #"{"error":{"type":"AUTHENTICATION_REQUIRED","message":"Bad token"}}"#) }
        }
        #expect(empty.filePaths().isEmpty)

        let vault = try TemporaryVault()
        defer { vault.remove() }
        let (result, _) = try await importAirtable(into: vault) { request, _ in
            let (path, query) = parts(of: request)
            if path.hasSuffix("tbl00000000000001"), query["fields[]"] == nil, query["offset"] != nil {
                return jsonAnswer(429, #"{"errors":[{"error":"PUBLIC_API_BILLING_LIMIT_EXCEEDED","message":"Limit."}]}"#)
            }
            return account.answer(request)
        }
        #expect(result.stoppedBecause == "The Airtable workspace has used up its API calls of this month (Limit.).")
        #expect(vault.exists("Airtable/Garden 2026/Plants/Sage.md"))
        #expect(!vault.exists("Airtable/Garden 2026/Beds.base"))
        #expect(try vault.text("Airtable/Airtable import report.md").contains("the import ended early"))
    }

    @Test("A cancelled import keeps what it wrote and says so")
    func cancelled() async throws {
        let account = try FakeAirtable.fixture()
        let vault = try TemporaryVault()
        defer { vault.remove() }
        let clock = VirtualClock()
        let transport = ScriptedAirtable(clock: clock) { request, _ in
            let (path, query) = parts(of: request)
            if path.hasSuffix("tbl00000000000002"), query["fields[]"] == nil { withUnsafeCurrentTask { $0?.cancel() } }
            return account.answer(request)
        }
        let client = AirtableAPIClient(transport: transport, clock: clock)
        let destination = FolderImportDestination(vaultFolder: vault.folder)
        let result = try await Task { try await AirtableAPIImporter.importBases(client: client, into: destination, options: airtableOptions()) }.value
        #expect(result.wasCancelled)
        #expect(result.stoppedBecause == nil)
        #expect(vault.exists("Airtable/Garden 2026/Plants/Sage.md"))
        #expect(!vault.exists("Airtable/Garden 2026/Beds/North bed.md"))
        #expect(try vault.text("Airtable/Airtable import report.md").contains("the import was stopped before its end"))
    }

    @Test("An attachment whose address has expired is asked for again with its record, and one no longer there is reported")
    func expiredAddresses() async throws {
        var account = try FakeAirtable.table(fields: #"[{"id":"fld1","name":"Name","type":"singleLineText"},{"id":"fld2","name":"Files","type":"multipleAttachments"}]"#, records: """
            [{"id":"recA","fields":{"fld1":"A","fld2":[{"id":"att1","url":"https://files.example.com/old","filename":"a.txt"}]}},
             {"id":"recB","fields":{"fld1":"B","fld2":[{"id":"att2","url":"https://files.example.com/gone","filename":"b.txt"}]}},
             {"id":"recC","fields":{"fld1":"C","fld2":[{"id":"att3","url":"file:///etc/passwd","filename":"c.txt"}]}}]
            """)
        account.files["https://files.example.com/new"] = Array("fresh".utf8)
        let served = account
        let vault = try TemporaryVault()
        defer { vault.remove() }
        let (result, requests) = try await importAirtable(into: vault) { request, _ in
            if parts(of: request).path == "app1/tbl1/recA" {
                return jsonAnswer(200, #"{"id":"recA","fields":{"fld2":[{"id":"att1","url":"https://files.example.com/new","filename":"a.txt"}]}}"#)
            }
            return served.answer(request)
        }
        #expect(try vault.text("Airtable/Base/Table/Attachments/a.txt") == "fresh")
        #expect(try vault.text("Airtable/Base/Table/A.md").contains("\"[[Airtable/Base/Table/Attachments/a.txt]]\""))
        #expect(try vault.text("Airtable/Base/Table/B.md").contains("- b.txt"))
        #expect(result.reports("the attachment b.txt could not be downloaded: Airtable refused a request (410: the file was not given)."))
        #expect(result.reports("the attachment c.txt has no web address to download it from"))
        #expect(!requests.contains { $0.url.hasPrefix("file:") })
        #expect(result.stoppedBecause == nil)
    }

    @Test("A file its server keeps refusing, or gives a part of, is reported and holds up nothing; a lost network ends the import")
    func damagedFiles() async throws {
        let account = try FakeAirtable.table(fields: #"[{"id":"fld1","name":"Name","type":"singleLineText"},{"id":"fld2","name":"Files","type":"multipleAttachments"}]"#, records: """
            [{"id":"recA","fields":{"fld1":"A","fld2":[{"id":"att1","url":"https://files.example.com/busy","filename":"a.bin"},
                                                       {"id":"att2","url":"https://files.example.com/part","filename":"b.bin"}]}},
             {"id":"recB","fields":{"fld1":"B","fld2":[{"id":"att3","url":"https://files.example.com/lost","filename":"c.bin"}]}},
             {"id":"recC","fields":{"fld1":"C"}}]
            """)
        let vault = try TemporaryVault()
        defer { vault.remove() }
        let (result, _) = try await importAirtable(into: vault) { request, _ in
            switch request.url {
            case "https://files.example.com/busy": return AirtableResponse(status: 503, body: [])
            case "https://files.example.com/part":
                guard request.headers == [AirtableHeader(name: "Range", value: "bytes=0-8388607")] else { return AirtableResponse(status: 404, body: []) }
                return AirtableResponse(status: 206, headers: [AirtableHeader(name: "Content-Range", value: "bytes 0-2/9")], body: [1, 2, 3])
            case "https://files.example.com/lost": throw URLError(.networkConnectionLost)
            default: return account.answer(request)
            }
        }
        #expect(result.reports("the attachment a.bin could not be downloaded: Airtable refused a request (503"))
        #expect(result.reports("the attachment b.bin could not be downloaded whole: "))
        #expect(try vault.text("Airtable/Base/Table/A.md").contains("  - a.bin\n  - b.bin\n"))
        #expect(result.stoppedBecause?.hasPrefix("Airtable could not be reached (the network was lost") == true)
        #expect(!vault.exists("Airtable/Base/Table/B.md") && !vault.exists("Airtable/Base/Table/C.md"))
    }

    @Test("Records made and deleted during the import are imported and reported")
    func changedDuringImport() async throws {
        let field = #"[{"id":"fld1","name":"Name","type":"singleLineText"}]"#
        let before = try FakeAirtable.table(fields: field, records: #"[{"id":"recA","fields":{"fld1":"A"}},{"id":"recB","fields":{"fld1":"B"}}]"#)
        let after = try FakeAirtable.table(fields: field, records: #"[{"id":"recB","fields":{"fld1":"B"}},{"id":"recC","fields":{"fld1":"B"}}]"#)
        let vault = try TemporaryVault()
        defer { vault.remove() }
        let (result, _) = try await importAirtable(into: vault) { request, _ in
            parts(of: request).query["fields[]"] == nil ? after.answer(request) : before.answer(request)
        }
        #expect(vault.filePaths().filter { !$0.hasPrefix(".obsidian") }
            == ["Airtable/Airtable import report.md", "Airtable/Base/Table.base", "Airtable/Base/Table/B 2.md", "Airtable/Base/Table/B.md"])
        #expect(result.reports("1 record deleted in Airtable during the import"))
    }

    // MARK: Values

    @Test("Values of another form than their field's type, errors and unknown types are kept as they are or reported")
    func unexpectedValues() async throws {
        let account = try FakeAirtable.table(fields: """
            [{"id":"fld1","name":"Name","type":"formula","options":{"isValid":true}},{"id":"fld2","name":"Count","type":"number"},
             {"id":"fld3","name":"Day","type":"date"},{"id":"fld4","name":"New kind","type":"hologram"},{"id":"fld5","type":"singleLineText"},
             {"id":"fld6","name":"Same","type":"singleLineText"},{"id":"fld7","name":"same","type":"singleLineText"},{"name":"No identifier","type":"number"},
             {"id":"fld8","name":"Links","type":"multipleRecordLinks"},{"id":"fld9","name":"Flag","type":"formula","options":{"result":null}},{"id":"fld10","name":"aliases","type":"multipleSelects"},
             {"id":"fld11","name":"Day of result","type":"formula","options":{"result":{"type":"date"}}}]
            """, records: """
            [{"id":"recA","fields":{"fld1":{"error":"#ERROR!"},"fld2":"many","fld3":"soon","fld4":{"text":"shape"},"fld5":"x: y","fld6":"1","fld7":"2",
              "fld8":{"a":1},"fld9":true,"fld10":["b"],"fld11":"2026-05-01T00:00:00.000Z"}},
             {"id":"recB","fields":"none"},{"fields":{"fld1":"No identifier"}},{"id":"../recC","fields":{"fld1":"Out"}},17,null]
            """)
        let vault = try TemporaryVault()
        defer { vault.remove() }
        let (result, _) = try await importAirtable(into: vault, options: airtableOptions(secondsAhead: -18_000)) { request, _ in account.answer(request) }
        #expect(try vault.text("Airtable/Base/Table/Untitled.md") == """
            ---
            airtable-id: recA
            Count: many
            Day: soon
            New kind: shape
            Field 5: "x: y"
            Same: "1"
            same 2: "2"
            Flag: true
            aliases (field):
              - b
            Day of result: 2026-05-01
            ---

            """)
        #expect(vault.exists("Airtable/Base/Table/Untitled 2.md"))
        #expect(!vault.exists("Airtable/Base/Table/Untitled 3.md"))
        #expect(result.reports("a result of “Name” that is no value (#ERROR!) was left out"))
        #expect(result.reports("a record without an identifier was left out (4 times)"))
        #expect(result.reports("“New kind” is of a type the importer does not know (hologram)"))
        #expect(result.reports("a value of “Links” in a form the importer does not know was left out"))
    }

    @Test("Names no file can have stay whole in the note, and lead nowhere outside the import")
    func hostileNames() async throws {
        var account = try FakeAirtable.table(fields: #"[{"id":"fld1","name":"Name","type":"singleLineText"},{"id":"fld2","name":"Files","type":"multipleAttachments"}]"#, records: """
            [{"id":"recA","fields":{"fld1":"../../escape","fld2":[{"id":"att1","url":"https://files.example.com/1","filename":"../../../evil.sh"}]}},
             {"id":"recB","fields":{"fld1":"[[a|b]]"}},{"id":"recC","fields":{"fld1":"\\u0000"}}]
            """)
        account.bases = [try JSONValue.parse(#"{"id":"app1","name":"../.."}"#), try JSONValue.parse(#"{"id":"../app2","name":"Out"}"#), .null]
        account.files["https://files.example.com/1"] = [1]
        let served = account
        let vault = try TemporaryVault()
        defer { vault.remove() }
        let (_, requests) = try await importAirtable(into: vault) { request, _ in served.answer(request) }
        #expect(vault.filePaths().filter { !$0.hasPrefix(".obsidian") } == [
            "Airtable/Airtable import report.md", "Airtable/Untitled/Table.base", "Airtable/Untitled/Table/Attachments/evil.sh",
            "Airtable/Untitled/Table/Untitled.md", "Airtable/Untitled/Table/a b.md", "Airtable/Untitled/Table/escape.md",
        ])
        #expect(try vault.text("Airtable/Untitled/Table/escape.md").contains("title: ../../escape"))
        #expect(!requests.contains { $0.url.contains("app2") })
    }

    @Test("Answers cut short or of another shape are reported and end in no crash", arguments: [
        "{}", "[]", "null", "17", "{\"records\":{}}", "{\"records\":[", "{\"tables\":[]}", "{\"tables\":[null,{\"id\":\"tbl1\"}]}", "",
    ])
    func malformedAnswers(body: String) async throws {
        let account = try FakeAirtable.fixture()
        for part in ["/tables", "tbl00000000000001"] {
            let vault = try TemporaryVault()
            defer { vault.remove() }
            let (result, _) = try await importAirtable(into: vault) { request, _ in
                parts(of: request).path.hasSuffix(part) ? jsonAnswer(200, body) : account.answer(request)
            }
            #expect(vault.exists(result.reportPath.description))
            #expect(part == "/tables" || vault.exists("Airtable/Garden 2026/Beds/North bed.md"))
        }
    }

    @Test("Without a time zone the times are UTC, which the report says")
    func coordinatedUniversalTime() async throws {
        let account = try FakeAirtable.fixture()
        let vault = try TemporaryVault()
        defer { vault.remove() }
        let (result, _) = try await importAirtable(into: vault, options: airtableOptions(secondsAhead: nil)) { request, _ in account.answer(request) }
        #expect(try vault.text("Airtable/Garden 2026/Plants/Sage.md").contains("Last watered: 2026-05-01T22:15:00\n"))
        #expect(result.reports("times are written in UTC"))
    }

    @Test("Rich text: check boxes get their list marker outside code, mentions the words they show; plain text reads as written")
    func longTexts() {
        #expect(AirtableText.markdown(ofRichText: "[x]\n[X] a\n[x](https://example.com)\n~~~\n") == "- [x]\n- [x] a\n[x](https://example.com)\n~~~")
        #expect(AirtableText.withoutMentionMarks("a <airtable:mention id=\"usr1\">@B</airtable:mention>, <airtable:mention") == "a @B, <airtable:mention")
        #expect(AirtableText.markdown(ofPlainText: "a\r\n# b\n\n\n[x] c") == "a  \n\\# b\n\n[x] c\n")
    }
}

/// The calls of an import's progress.
private final class ProgressSteps: @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [String] = []

    func add(_ done: Int, _ total: Int) {
        lock.withLock { steps.append("\(done)/\(total)") }
    }

    var all: [String] {
        lock.withLock { steps }
    }
}
