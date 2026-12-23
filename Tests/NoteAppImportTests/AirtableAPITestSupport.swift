/**
 * File: AirtableAPITestSupport.swift
 * ----------------------------------
 * Layer: Tests
 * Description: Airtable's Web API answered without a network for the tests: a clock whose waits pass at once, a transport
 *              scripted request by request, and a made-up account served as Airtable serves one, page by page.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import Foundation
import ImporterCore
import ImporterTestSupport
@testable import NoteAppImport
import NotionImport

/// A clock whose waits pass at once and move its time on, recording each wait.
actor VirtualClock: AirtableClock {
    private(set) var now: Int64 = 0
    private(set) var waits: [Int64] = []

    func nowMilliseconds() -> Int64 { now }

    func sleep(milliseconds: Int64) throws {
        try Task.checkCancellation()
        waits.append(milliseconds)
        now += milliseconds
    }
}

/// A transport that answers each request with `answer`, given the request and how many came before it, and records
/// every request with the time it was sent at.
actor ScriptedAirtable: AirtableTransport {
    private let clock: VirtualClock
    private let answer: @Sendable (AirtableRequest, Int) async throws -> AirtableResponse
    private(set) var requests: [(request: AirtableRequest, at: Int64)] = []

    init(clock: VirtualClock, answer: @escaping @Sendable (AirtableRequest, Int) async throws -> AirtableResponse) {
        self.clock = clock
        self.answer = answer
    }

    func send(_ request: AirtableRequest) async throws -> AirtableResponse {
        let count = requests.count
        requests.append((request, await clock.nowMilliseconds()))
        return try await answer(request, count)
    }
}

/// An answer with a JSON body.
func jsonAnswer(_ status: Int, _ json: String, headers: [AirtableHeader] = []) -> AirtableResponse {
    AirtableResponse(status: status, headers: headers, body: Array(json.utf8))
}

/// The path of a request to the API, without the API's own address and the query, and the query's items decoded.
func parts(of request: AirtableRequest) -> (path: String, query: [String: String]) {
    let address = String(request.url.dropFirst(AirtableAPIClient.baseAddress.count)).pieces(separatedBy: "?")
    var query: [String: String] = [:]
    for item in address.dropFirst().joined().pieces(separatedBy: "&") where !item.isEmpty {
        let pair = item.pieces(separatedBy: "=")
        query[pair[0].percentDecoded ?? ""] = pair.dropFirst().joined(separator: "=").percentDecoded
    }
    return (address[0], query)
}

/// A made-up Airtable account: its bases, their tables, the tables' records and the files attached to them.
struct FakeAirtable: Sendable {
    var bases: [JSONValue] = []
    var tables: [String: [JSONValue]] = [:]
    var records: [String: [JSONValue]] = [:]
    /// Files by address, each served whole.
    var files: [String: [UInt8]] = [:]
    /// Records a page, fewer than Airtable's hundred, so that a small table has several pages.
    var pageSize = 2

    /// The account of `Tests/Fixtures/Airtable/workspace.json`.
    static func fixture() throws -> FakeAirtable {
        let json = try JSONValue.parse(Array(try Data(contentsOf: fixturesFolder.appendingPathComponent("Airtable/workspace.json"))), maximumDepth: 64)
        var account = FakeAirtable()
        account.bases = json["bases"]?.elements ?? []
        for (base, tables) in json["tables"]?.members ?? [] { account.tables[base] = tables.elements }
        for (table, records) in json["records"]?.members ?? [] { account.records[table] = records.elements }
        for (address, text) in json["files"]?.members ?? [] { account.files[address] = Array((text.string ?? "").utf8) }
        return account
    }

    /// An account of one base with one table, `records` given as JSON.
    static func table(fields: String, records: String, views: String = "[]") throws -> FakeAirtable {
        var account = FakeAirtable()
        account.bases = [try JSONValue.parse(#"{"id":"app1","name":"Base","permissionLevel":"read"}"#)]
        account.tables["app1"] = [try JSONValue.parse(#"{"id":"tbl1","name":"Table","primaryFieldId":"fld1","fields":\#(fields),"views":\#(views)}"#)]
        account.records["tbl1"] = try JSONValue.parse(records).elements
        return account
    }

    /// Airtable's answer to `request`.
    func answer(_ request: AirtableRequest) -> AirtableResponse {
        if let file = files[request.url] { return AirtableResponse(status: 200, body: file) }
        guard request.url.hasPrefix(AirtableAPIClient.baseAddress) else { return AirtableResponse(status: 410, body: []) }
        let (path, query) = parts(of: request)
        let names = path.pieces(separatedBy: "/")
        let refused = jsonAnswer(403, #"{"error":{"type":"INVALID_PERMISSIONS_OR_MODEL_NOT_FOUND","message":"Invalid permissions, or the requested model was not found."}}"#)
        if names == ["meta", "bases"] { return jsonAnswer(200, JSONValue.object([("bases", .array(bases))]).text) }
        if names.count == 4, names[0] == "meta", names[3] == "tables" {
            return tables[names[2]].map { jsonAnswer(200, JSONValue.object([("tables", .array($0))]).text) } ?? refused
        }
        guard names.count >= 2, tables[names[0]] != nil, let listed = records[names[1]] else { return refused }
        if names.count == 3 { return listed.first { $0["id"]?.string == names[2] }.map { jsonAnswer(200, $0.text) } ?? refused }
        let start = query["offset"].flatMap { Int($0.dropFirst("itr/".count)) } ?? 0
        let end = min(listed.count, start + pageSize)
        var page = Array(listed[min(start, end)..<end])
        if let field = query["fields[]"] {
            page = page.map { record in
                .object([("id", record["id"] ?? .null), ("createdTime", record["createdTime"] ?? .null),
                         ("fields", .object((record["fields"]?.members ?? []).filter { $0.key == field }))])
            }
        }
        var members: [(key: String, value: JSONValue)] = [("records", .array(page))]
        if end < listed.count { members.append(("offset", .string("itr/\(end)"))) }
        return jsonAnswer(200, JSONValue.object(members).text)
    }
}
