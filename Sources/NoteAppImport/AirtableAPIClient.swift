/**
 * File: AirtableAPIClient.swift
 * -----------------------------
 * Layer: Note apps
 * Description: Airtable's Web API as the importer reaches it: requests through the transport the host fills, kept to
 *              Airtable's rate, waiting and trying again on 429 and 5xx answers and while the network is lost, and records
 *              read page by page, from the start again when Airtable drops its place in a list.
 *
 * Authors: Bahey Shalash
 * Version: 0.1
 * Date: 23/12/2026
 */

import ImporterCore
import NotionImport

/// A request to Airtable's API or to a file Airtable links to, always a `GET`: an import changes nothing in Airtable.
/// The host adds what the importer never sees: the token, as `Authorization: Bearer …`, on requests to Airtable's API
/// only (`isAirtableAPI`), never on a file's address, and never on an address a request is redirected to.
public struct AirtableRequest: Equatable, Sendable {
    /// The whole address, `https://api.airtable.com/v0/…` or a file's own address.
    public var url: String
    public var headers: [AirtableHeader]
    /// Whether the request goes to Airtable's API, so the host adds the token.
    public var isAirtableAPI: Bool

    public init(url: String, headers: [AirtableHeader] = [], isAirtableAPI: Bool) {
        self.url = url
        self.headers = headers
        self.isAirtableAPI = isAirtableAPI
    }
}

/// Headers, answers and the clock are those of the import through Notion's API, so that a host writes them once.
public typealias AirtableHeader = NotionHeader
public typealias AirtableResponse = NotionResponse
public typealias AirtableClock = NotionClock

/// Sends requests: `URLSession` in a linked host, the plugin runtime's `requestUrl` in a WebAssembly build, scripted
/// answers in the tests. Throwing means the request did not get an answer (the network is lost or the request timed
/// out), which the client waits on and tries again.
public protocol AirtableTransport: Sendable {
    func send(_ request: AirtableRequest) async throws -> AirtableResponse
}

/// Why a request to Airtable failed for good.
public enum AirtableAPIError: Error, Equatable, Sendable, CustomStringConvertible {
    /// 401: the token is wrong, has expired or was revoked.
    case unauthorized(String)
    /// 403 or 404: the token does not reach the base, lacks a scope, or the base or table is gone.
    case notAllowed(String)
    /// 429 for the month's calls, which no waiting within an import ends.
    case monthlyLimitReached(String)
    /// Another answer Airtable refused the request with: its status, the type Airtable gives and its message.
    case refused(status: Int, type: String, message: String)
    /// Airtable kept answering 429 or 5xx, or the network stayed lost, through every wait.
    case unavailable(String)
    /// An answer that is not what Airtable sends.
    case unreadableAnswer(String)

    public var description: String {
        switch self {
        case .unauthorized(let message):
            return "Airtable refused the token (\(message)). Make a new one on Airtable's page for personal access tokens and import again."
        case .notAllowed(let message):
            return "Airtable did not give this base or table (\(message)): the token must have access to the base, and the scopes "
                + "data.records:read and schema.bases:read."
        case .monthlyLimitReached(let message):
            return "The Airtable workspace has used up its API calls of this month (\(message))."
        case .refused(let status, let type, let message):
            return "Airtable refused a request (\(status)\(type.isEmpty || type == message ? "" : " " + type): \(message))."
        case .unavailable(let message):
            return "Airtable could not be reached (\(message))."
        case .unreadableAnswer(let message):
            return "Airtable answered something the importer cannot read (\(message))."
        }
    }

    /// Whether every later request would fail the same way, so that the import stops.
    var endsImport: Bool {
        switch self {
        case .unauthorized, .monthlyLimitReached, .unavailable: return true
        case .notAllowed, .refused, .unreadableAnswer: return false
        }
    }
}

/// How the client keeps to Airtable's limits: five requests a second for a base, and, after a 429, thirty seconds
/// before Airtable answers again.
public struct AirtableRequestPolicy: Equatable, Sendable {
    /// Requests a second, sent evenly apart.
    public var requestsPerSecond: Int
    /// The wait after a 429 that does not say how long to wait.
    public var waitAfterLimitMilliseconds: Int64
    /// The first wait after a 5xx answer or a lost network, doubled at each failure up to `longestWaitMilliseconds`.
    public var firstWaitMilliseconds: Int64
    public var longestWaitMilliseconds: Int64
    /// How long a request is tried again before it fails for good.
    public var giveUpAfterMilliseconds: Int64
    /// How long a file is asked for again while its server refuses it, so that one damaged file holds up no import.
    public var giveUpOnFileAfterMilliseconds: Int64

    public init(requestsPerSecond: Int = 5, waitAfterLimitMilliseconds: Int64 = 30_000, firstWaitMilliseconds: Int64 = 1_000,
                longestWaitMilliseconds: Int64 = 60_000, giveUpAfterMilliseconds: Int64 = 15 * 60_000,
                giveUpOnFileAfterMilliseconds: Int64 = 2 * 60_000) {
        self.requestsPerSecond = requestsPerSecond
        self.waitAfterLimitMilliseconds = waitAfterLimitMilliseconds
        self.firstWaitMilliseconds = firstWaitMilliseconds
        self.longestWaitMilliseconds = longestWaitMilliseconds
        self.giveUpAfterMilliseconds = giveUpAfterMilliseconds
        self.giveUpOnFileAfterMilliseconds = giveUpOnFileAfterMilliseconds
    }
}

/// Airtable's API: each request sent through the transport at Airtable's rate and tried again while Airtable is busy or
/// the network is lost, each answer read as JSON, and lists read to their end.
public actor AirtableAPIClient {
    public static let baseAddress = "https://api.airtable.com/v0/"

    private let transport: any AirtableTransport
    private let clock: any AirtableClock
    private let policy: AirtableRequestPolicy
    /// When the last request to the API was sent.
    private var lastRequestMilliseconds: Int64?
    /// Requests sent, and those sent again after a 429, a 5xx or a lost network, for the tests.
    public private(set) var sentRequestCount = 0
    public private(set) var retriedRequestCount = 0

    public init(transport: any AirtableTransport, clock: any AirtableClock, policy: AirtableRequestPolicy = AirtableRequestPolicy()) {
        self.transport = transport
        self.clock = clock
        self.policy = policy
    }

    // MARK: Endpoints

    /// Every base the token reaches, for a host that lets the person choose among them.
    public func bases() async throws -> [AirtableBase] {
        var bases: [AirtableBase] = []
        var offsets: Set<String> = []
        var offset: String?
        repeat {
            let page = try await get(["meta", "bases"], query: offset.map { [("offset", $0)] } ?? [])
            guard case .array(let listed)? = page["bases"] else { throw AirtableAPIError.unreadableAnswer("a list of bases without bases") }
            for json in listed {
                if let base = AirtableBase(json), !bases.contains(where: { $0.identifier == base.identifier }) { bases.append(base) }
            }
            offset = page["offset"]?.string
            if let offset, !offsets.insert(offset).inserted { throw AirtableAPIError.unreadableAnswer("the same page of bases twice") }
        } while offset != nil
        return bases
    }

    /// The tables of a base, with their fields and views, in the base's order.
    public func tables(ofBase base: String) async throws -> [AirtableTable] {
        let schema = try await get(["meta", "bases", base, "tables"], query: [("include", "visibleFieldIds")])
        guard case .array(let listed)? = schema["tables"] else { throw AirtableAPIError.unreadableAnswer("a base without its tables") }
        var tables: [AirtableTable] = []
        for json in listed {
            if let table = AirtableTable(json), !tables.contains(where: { $0.identifier == table.identifier }) { tables.append(table) }
        }
        return tables
    }

    /// One record, its cells by field identifier.
    func record(_ record: String, ofTable table: String, inBase base: String) async throws -> JSONValue {
        try await get([base, table, record], query: [("returnFieldsByFieldId", "true")])
    }

    /// `GET /v0/<path>` with `query` added, read as JSON.
    func get(_ path: [String], query: [(name: String, value: String)] = []) async throws -> JSONValue {
        let response = try await send(AirtableRequest(url: AirtableAPIClient.address(path, query: query), isAirtableAPI: true))
        let answer = try? JSONValue.parse(response.body)
        guard (200..<300).contains(response.status) else {
            throw AirtableAPIClient.failure(status: response.status, answer: answer ?? .null)
        }
        guard let answer else { throw AirtableAPIError.unreadableAnswer("status \(response.status), \(response.body.count) bytes") }
        return answer
    }

    /// The bytes of a file from `start` on, at most `pieceSize` of them, and where the next piece starts, `nil` at the
    /// file's end. A server that ignores ranges gives the rest of the file as one piece. The request carries no token.
    func piece(ofFileAt url: String, from start: Int, pieceSize: Int) async throws -> (bytes: [UInt8], next: Int?) {
        let range = AirtableHeader(name: "Range", value: "bytes=\(start)-\(start + pieceSize - 1)")
        let response = try await send(AirtableRequest(url: url, headers: [range], isAirtableAPI: false))
        // Past the end, which an empty file is from its start.
        if response.status == 416 { return ([], nil) }
        guard (200..<300).contains(response.status) else {
            throw AirtableAPIError.refused(status: response.status, type: "", message: "the file was not given")
        }
        guard response.status == 206 else { return (Array(response.body.dropFirst(start)), nil) }
        // `Content-Range: bytes 0-8388607/20000000` says the file's size after the slash.
        let total = response.header("Content-Range")?.pieces(separatedBy: "/").last.flatMap { Int($0.trimmingSpaces()) }
        let next = start + response.body.count
        let isWhole = response.body.isEmpty || total.map { next >= $0 } ?? (response.body.count < pieceSize)
        return (response.body, isWhole ? nil : next)
    }

    // MARK: Sending

    static func address(_ path: [String], query: [(name: String, value: String)]) -> String {
        var address = baseAddress + path.map { NotionAPIClient.percentEncoded($0) }.joined(separator: "/")
        for (index, item) in query.enumerated() {
            address += (index == 0 ? "?" : "&") + NotionAPIClient.percentEncoded(item.name) + "=" + NotionAPIClient.percentEncoded(item.value)
        }
        return address
    }

    /// The error of a refused request. Airtable gives it as `{"error": "NOT_FOUND"}`, as `{"error": {"type": …,
    /// "message": …}}`, or, for the month's calls, as `{"errors": [{"error": …, "message": …}]}`.
    static func failure(status: Int, answer: JSONValue) -> AirtableAPIError {
        let listed = answer["errors"]?.elements.first
        let type = answer["error"]?.string ?? answer["error"]?["type"]?.string ?? listed?["error"]?.string ?? ""
        let message = answer["error"]?["message"]?.string ?? answer["message"]?.string ?? listed?["message"]?.string
            ?? (type.isEmpty ? "no message" : type)
        switch status {
        case 401: return .unauthorized(message)
        case 403, 404: return .notAllowed(message)
        case 429 where type.contains(text: "BILLING_LIMIT"): return .monthlyLimitReached(message)
        default: return .refused(status: status, type: type, message: message)
        }
    }

    /// Sends `request` at Airtable's rate and tries it again on 429, 5xx and a lost network, until the policy gives up.
    private func send(_ request: AirtableRequest) async throws -> AirtableResponse {
        let started = await clock.nowMilliseconds()
        var wait = policy.firstWaitMilliseconds
        while true {
            if Task.isCancelled { throw CancellationError() }
            if request.isAirtableAPI { try await waitForTurn() }
            sentRequestCount += 1
            let response: AirtableResponse
            do {
                response = try await transport.send(request)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try await waitToTryAgain(wait, since: started, reason: "the network was lost (\(ImportReport.text(describing: error)))")
                wait = min(wait * 2, policy.longestWaitMilliseconds)
                continue
            }
            guard response.status == 429 || (500..<600).contains(response.status) else { return response }
            // A file's server that keeps refusing it says nothing about Airtable's API.
            if !request.isAirtableAPI, await clock.nowMilliseconds() - started >= policy.giveUpOnFileAfterMilliseconds { return response }
            if response.status == 429 {
                if let answer = try? JSONValue.parse(response.body) {
                    let failure = AirtableAPIClient.failure(status: 429, answer: answer)
                    if case .monthlyLimitReached = failure { throw failure }
                }
                // No answer is waited for longer than a day, however large the number written.
                let retryAfter = response.header("Retry-After").flatMap { Int64($0.trimmingSpaces()) }.map { min(max($0, 1), 86_400) * 1_000 }
                try await waitToTryAgain(retryAfter ?? policy.waitAfterLimitMilliseconds, since: started, reason: "Airtable asked to slow down (429)")
            } else {
                try await waitToTryAgain(wait, since: started, reason: "Airtable answered \(response.status)")
                wait = min(wait * 2, policy.longestWaitMilliseconds)
            }
        }
    }

    private func waitToTryAgain(_ wait: Int64, since started: Int64, reason: String) async throws {
        let now = await clock.nowMilliseconds()
        guard now - started + wait <= policy.giveUpAfterMilliseconds else { throw AirtableAPIError.unavailable(reason) }
        retriedRequestCount += 1
        try await clock.sleep(milliseconds: wait)
    }

    /// Waits until a request may follow the last one. Requests are spread evenly, none saved up for a burst: a second with
    /// one request too many costs thirty.
    private func waitForTurn() async throws {
        let interval = Int64((1_000 + max(1, policy.requestsPerSecond) - 1) / max(1, policy.requestsPerSecond))
        while true {
            let now = await clock.nowMilliseconds()
            guard let last = lastRequestMilliseconds, now - last < interval else {
                lastRequestMilliseconds = now
                return
            }
            try await clock.sleep(milliseconds: interval - (now - last))
        }
    }
}

/// The records of a table, a page of at most a hundred at a time, their cells by field identifier.
///
/// Airtable keeps a list's place for a while only. When it has dropped it, the list is read from its start again, so a
/// record can be given twice, and the reader passes over those it knows.
struct AirtableRecordPages {
    private static let mostRestarts = 5

    private let client: AirtableAPIClient
    private let path: [String]
    private let query: [(name: String, value: String)]
    private var offset: String?
    private var offsets: Set<String> = []
    private var restartCount = 0
    private var isAtEnd = false

    /// The records of `table`, with the cells of `fields` alone, or with every cell and the number of comments when `nil`.
    init(client: AirtableAPIClient, base: String, table: String, fields: [String]? = nil) {
        self.client = client
        path = [base, table]
        var query = [("pageSize", "100"), ("returnFieldsByFieldId", "true")]
        for field in fields ?? [] { query.append(("fields[]", field)) }
        if fields == nil { query.append(("recordMetadata[]", "commentCount")) }
        self.query = query.map { (name: $0.0, value: $0.1) }
    }

    /// The next page, `nil` after the last.
    mutating func next() async throws -> [JSONValue]? {
        while !isAtEnd {
            do {
                let page = try await client.get(path, query: query + (offset.map { [(name: "offset", value: $0)] } ?? []))
                guard case .array(let records)? = page["records"] else { throw AirtableAPIError.unreadableAnswer("a list of records without records") }
                offset = page["offset"]?.string
                if let offset {
                    guard offsets.insert(offset).inserted else { throw AirtableAPIError.unreadableAnswer("the same page of records twice") }
                } else {
                    isAtEnd = true
                }
                return records
            } catch let error as AirtableAPIError {
                guard case .refused(_, "LIST_RECORDS_ITERATOR_NOT_AVAILABLE", _) = error, offset != nil,
                    restartCount < AirtableRecordPages.mostRestarts
                else { throw error }
                restartCount += 1
                offset = nil
                offsets = []
            }
        }
        return nil
    }
}
