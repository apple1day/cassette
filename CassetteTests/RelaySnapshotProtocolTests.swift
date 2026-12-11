// Cassette — Music client for Subsonic/OpenSubsonic servers
// Licensed under the Mozilla Public License 2.0.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
#if canImport(Cassette)
@testable import Cassette
#else
@testable import CassetteHealthRelayCore
#endif

private nonisolated enum RelayStubReply: Sendable {
    case response(Int, Data)
    case failure(URLError.Code)
}

private nonisolated struct RelayStubRequest: Sendable {
    let request: URLRequest
    let body: Data
}

/// Each test owns a distinct host; replies and request recording are protected because
/// URLSession invokes URLProtocol on its own queue, outside the test's main actor.
private final class SnapshotProtocolStub: URLProtocol, @unchecked Sendable {
    nonisolated static let lock = NSLock()
    nonisolated(unsafe) static var replies: [String: [RelayStubReply]] = [:]
    nonisolated(unsafe) static var requests: [String: [RelayStubRequest]] = [:]

    nonisolated static func install(host: String, replies: [RelayStubReply]) {
        lock.withLock {
            Self.replies[host] = replies
            requests[host] = []
        }
    }

    nonisolated static func recorded(_ base: String) -> [RelayStubRequest] {
        lock.withLock { requests[URL(string: base)!.host!] ?? [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(buffer, count: count)
            }
        }
        let host = request.url!.host!
        let reply = Self.lock.withLock { () -> RelayStubReply in
            Self.requests[host, default: []].append(RelayStubRequest(request: request, body: body))
            guard var remaining = Self.replies[host], !remaining.isEmpty else {
                return .response(500, Data("{}".utf8))
            }
            let reply = remaining.removeFirst()
            Self.replies[host] = remaining
            return reply
        }
        switch reply {
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .response(let status, let data):
            let response = HTTPURLResponse(url: request.url!, statusCode: status,
                httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

private nonisolated let protocolReadAt = Date(timeIntervalSince1970: 1_797_033_600.123456)
private nonisolated let protocolReceivedAt = Date(timeIntervalSince1970: 1_797_033_605)

private nonisolated func protocolSnapshot() -> HealthSnapshot {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    var result = HealthSnapshot.empty(now: protocolReadAt.addingTimeInterval(-86_400), calendar: calendar)
    result.activity = ActivitySummary(status: .ok, steps: 1234)
    result.heartRate = HeartRateSummary(status: .ok, averageBpm: 72, minimumBpm: 60, maximumBpm: 98)
    return result
}

private nonisolated func protocolTimestamp(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
}

private nonisolated func receiptJSON(_ snapshot: HealthSnapshot? = nil) throws -> Data {
    var object: [String: Any] = ["receivedAt": protocolTimestamp(protocolReceivedAt)]
    if let snapshot {
        object["snapshotProtocolVersion"] = 2
        object["day"] = snapshot.day
        object["timeZone"] = snapshot.timeZone
        object["generatedAt"] = protocolTimestamp(snapshot.generatedAt)
    }
    return try JSONSerialization.data(withJSONObject: object)
}

private nonisolated func storedJSON(_ snapshot: HealthSnapshot) throws -> Data {
    let value = try JSONSerialization.jsonObject(with: HealthSnapshot.encoder.encode(snapshot))
    return try JSONSerialization.data(withJSONObject: [
        "snapshot": value, "receivedAt": protocolTimestamp(protocolReceivedAt)
    ])
}

@Suite("Daily snapshot protocol and upload acknowledgement", .serialized)
@MainActor
struct RelaySnapshotProtocolTests {
    private func makeClient(_ replies: [RelayStubReply]) -> (RelayClient, String) {
        let host = "relay-\(UUID().uuidString.lowercased()).local"
        let base = "https://\(host)"
        SnapshotProtocolStub.install(host: host, replies: replies)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SnapshotProtocolStub.self]
        RelayStatusStore.shared.configure(base)
        return (RelayClient(configuration: configuration), base)
    }

    private func expectFailure(_ code: String, operation: () async throws -> Void) async {
        do {
            try await operation()
            Issue.record("Expected an unconfirmed upload or protocol failure: \(code)")
        } catch {
            #expect((error as? RelayFailure)?.code == code)
        }
    }

    @Test func versionTwoRevisionsUseReadTimeAndValidateWirePrecision() async throws {
        let original = protocolSnapshot()
        var prepared = original
        prepared.generatedAt = protocolReadAt
        let (client, base) = makeClient([
            .response(200, Data(#"{"status":"ok","apiVersion":1,"snapshotProtocolVersion":2}"#.utf8)),
            .response(200, try receiptJSON(prepared))
        ])
        let capabilities = try await client.snapshotProtocol(base: base)
        #expect(capabilities.version == 2)
        let first = capabilities.preparingBackfill(original, readAt: protocolReadAt)
        let later = capabilities.preparingBackfill(original, readAt: protocolReadAt.addingTimeInterval(60))
        #expect(first.day == original.day)
        #expect(first.timeZone == original.timeZone)
        #expect(first.generatedAt < later.generatedAt)
        let receipt = try await client.upload(first, base: base, snapshotProtocol: capabilities)
        #expect(receipt.receivedAt == protocolReceivedAt)
        #expect(!receipt.recoveredByReadback)
        let requests = SnapshotProtocolStub.recorded(base)
        #expect(requests.map { $0.request.url!.path } == ["/healthz", "/v1/snapshot"])
        let sent = try HealthSnapshot.decoder.decode(HealthSnapshot.self, from: requests[1].body)
        #expect(sent.day == original.day)
        #expect(protocolTimestamp(sent.generatedAt) == protocolTimestamp(protocolReadAt))
        #expect(sent.heartRate.averageBpm == 72)
    }

    @Test func legacyCapabilitiesPreserveOriginalPayloadAndAcceptLegacyReceipt() async throws {
        let original = protocolSnapshot()
        let (client, base) = makeClient([
            .response(200, Data(#"{"status":"ok","apiVersion":1}"#.utf8)),
            .response(200, try receiptJSON())
        ])
        let capabilities = try await client.snapshotProtocol(base: base)
        #expect(capabilities.version == 1)
        let prepared = capabilities.preparingBackfill(original, readAt: protocolReadAt)
        #expect(prepared.generatedAt == original.generatedAt)
        let receipt = try await client.upload(prepared, base: base, snapshotProtocol: capabilities)
        #expect(receipt.receivedAt == protocolReceivedAt)
        #expect(!receipt.recoveredByReadback)
    }

    @Test func lostHistoricalResponseUsesExactReadbackIdentityAndContent() async throws {
        let snapshot = protocolSnapshot()
        let (client, base) = makeClient([
            .failure(.networkConnectionLost), .response(200, try storedJSON(snapshot))
        ])
        let receipt = try await client.upload(snapshot, base: base)
        #expect(receipt.recoveredByReadback)
        #expect(receipt.receivedAt == protocolReceivedAt)
        let requests = SnapshotProtocolStub.recorded(base)
        #expect(requests.map { $0.request.httpMethod } == ["PUT", "GET"])
        let query = URLComponents(url: requests[1].request.url!, resolvingAgainstBaseURL: false)!.queryItems!
        #expect(query.first { $0.name == "day" }?.value == snapshot.day)
        #expect(query.first { $0.name == "timeZone" }?.value == snapshot.timeZone)
        #expect(query.first { $0.name == "generatedAt" }?.value == protocolTimestamp(snapshot.generatedAt))
    }

    @Test func oldServiceIgnoringQueryCannotConfirmAnotherDay() async throws {
        let snapshot = protocolSnapshot()
        var today = snapshot
        today.day = "2099-01-01"
        today.generatedAt = protocolReadAt
        let (client, base) = makeClient([
            .response(409, Data("{}".utf8)), .response(200, try storedJSON(today))
        ])
        await expectFailure("stale") { _ = try await client.upload(snapshot, base: base) }
    }

    @Test func readbackCannotConfirmDifferentContentInSameRevision() async throws {
        let snapshot = protocolSnapshot()
        var changed = snapshot
        changed.activity.steps = 9999
        let (client, base) = makeClient([
            .failure(.timedOut), .response(200, try storedJSON(changed))
        ])
        await expectFailure("uploadUnconfirmed") { _ = try await client.upload(snapshot, base: base) }
    }

    @Test func newerRevisionOfSameDayCannotConfirmLostOlderUpload() async throws {
        let snapshot = protocolSnapshot()
        var newer = snapshot
        newer.generatedAt = snapshot.generatedAt.addingTimeInterval(1)
        let (client, base) = makeClient([
            .failure(.timedOut), .response(200, try storedJSON(newer))
        ])
        await expectFailure("uploadUnconfirmed") { _ = try await client.upload(snapshot, base: base) }
    }

    @Test func conflictMayOnlyRecoverTheExactAlreadyStoredPayload() async throws {
        let snapshot = protocolSnapshot()
        let (client, base) = makeClient([
            .response(409, Data("{}".utf8)), .response(200, try storedJSON(snapshot))
        ])
        let receipt = try await client.upload(snapshot, base: base)
        #expect(receipt.recoveredByReadback)
    }

    @Test func serverErrorAfterCommitCanBeConfirmedByExactReadback() async throws {
        let snapshot = protocolSnapshot()
        let (client, base) = makeClient([
            .response(503, Data("{}".utf8)), .response(200, try storedJSON(snapshot))
        ])
        let receipt = try await client.upload(snapshot, base: base)
        #expect(receipt.recoveredByReadback)
    }

    @Test func incompleteOrMismatchedVersionTwoReceiptsNeverAcknowledge() async throws {
        let snapshot = protocolSnapshot()
        let cases: [[String: Any]] = [
            ["snapshotProtocolVersion": 2],
            ["snapshotProtocolVersion": 2, "day": "2099-01-01", "timeZone": snapshot.timeZone,
             "generatedAt": protocolTimestamp(snapshot.generatedAt)],
            ["snapshotProtocolVersion": 2, "day": snapshot.day, "timeZone": "Asia/Shanghai",
             "generatedAt": protocolTimestamp(snapshot.generatedAt)],
            ["snapshotProtocolVersion": 2, "day": snapshot.day, "timeZone": snapshot.timeZone,
             "generatedAt": protocolTimestamp(snapshot.generatedAt.addingTimeInterval(1))],
            ["day": snapshot.day]
        ]
        for fields in cases {
            var fields = fields
            fields["receivedAt"] = protocolTimestamp(protocolReceivedAt)
            let (client, base) = makeClient([
                .response(200, try JSONSerialization.data(withJSONObject: fields)),
                .response(404, Data("{}".utf8))
            ])
            await expectFailure("invalidReceipt") { _ = try await client.upload(snapshot, base: base) }
        }
    }

    @Test func negotiatedVersionTwoRejectsReceiptDowngrade() async throws {
        let snapshot = protocolSnapshot()
        let (client, base) = makeClient([
            .response(200, Data(#"{"status":"ok","apiVersion":1,"snapshotProtocolVersion":2}"#.utf8)),
            .response(200, try receiptJSON()), .response(404, Data("{}".utf8))
        ])
        let capabilities = try await client.snapshotProtocol(base: base)
        await expectFailure("invalidReceipt") {
            _ = try await client.upload(snapshot, base: base, snapshotProtocol: capabilities)
        }
    }

    @Test func malformedReceiptCanRecoverOnlyThroughExactReadback() async throws {
        let snapshot = protocolSnapshot()
        let (client, base) = makeClient([
            .response(200, Data("{}".utf8)), .response(200, try storedJSON(snapshot))
        ])
        let receipt = try await client.upload(snapshot, base: base)
        #expect(receipt.recoveredByReadback)
    }

    @Test func capabilityCannotBeReusedForAnotherService() async throws {
        let (client, base) = makeClient([
            .response(200, Data(#"{"status":"ok","apiVersion":1,"snapshotProtocolVersion":2}"#.utf8))
        ])
        let capabilities = try await client.snapshotProtocol(base: base)
        let (_, otherBase) = makeClient([])
        await expectFailure("serviceChanged") {
            _ = try await client.upload(protocolSnapshot(), base: otherBase, snapshotProtocol: capabilities)
        }
        #expect(SnapshotProtocolStub.recorded(otherBase).isEmpty)
    }

    @Test func unknownOrUnavailableCapabilityIsNeverAssumedVersionTwo() async throws {
        for json in [#"{"status":"ok","apiVersion":1,"snapshotProtocolVersion":3}"#,
                     #"{"status":"ok","apiVersion":2}"#,
                     #"{"status":"ok","apiVersion":1,"snapshotProtocolVersion":"2"}"#] {
            let (client, base) = makeClient([.response(200, Data(json.utf8))])
            await expectFailure("invalidService") { _ = try await client.snapshotProtocol(base: base) }
            #expect(SnapshotProtocolStub.recorded(base).count == 1)
        }
        let (client, base) = makeClient([.failure(.notConnectedToInternet)])
        await expectFailure("networkOffline") { _ = try await client.snapshotProtocol(base: base) }
        #expect(SnapshotProtocolStub.recorded(base).count == 1)
    }

    @Test func cancelledUploadDoesNotStartReadback() async throws {
        let (client, base) = makeClient([.failure(.cancelled)])
        await expectFailure("cancelled") { _ = try await client.upload(protocolSnapshot(), base: base) }
        #expect(SnapshotProtocolStub.recorded(base).count == 1)
    }

    @Test func timezoneWithPlusIsEncodedForGoQueryParser() throws {
        var snapshot = protocolSnapshot()
        snapshot.timeZone = "Etc/GMT+5"
        let url = try RelayClient.readbackURL(snapshot: snapshot, base: "https://relay.local")
        #expect(url.absoluteString.contains("%2B"))
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        #expect(query.first { $0.name == "timeZone" }?.value == "Etc/GMT+5")
    }

    @Test func unconfirmedProtocolUploadLeavesCheckpointPending() async throws {
        let snapshot = protocolSnapshot()
        let (client, base) = makeClient([
            .response(200, Data(#"{"status":"ok","apiVersion":1,"snapshotProtocolVersion":2}"#.utf8)),
            .failure(.networkConnectionLost), .response(404, Data("{}".utf8))
        ])
        let checkpoint = RecentBackfillCheckpoint(pendingDays: [snapshot.day, "2026-01-01"])
        var saved: RecentBackfillCheckpoint?
        await expectFailure("uploadUnconfirmed") {
            _ = try await RecentBackfillRunner.run(checkpoint, save: { saved = $0 }, process: { _ in
                #expect(saved == checkpoint)
                let capabilities = try await client.snapshotProtocol(base: base)
                let prepared = capabilities.preparingBackfill(snapshot, readAt: protocolReadAt)
                _ = try await client.upload(prepared, base: base, snapshotProtocol: capabilities)
                return .completed
            })
        }
        #expect(saved?.pendingDays == checkpoint.pendingDays)
        #expect(saved?.lastCompletedAt == nil)
    }

    @Test func successfulBackfillDoesNotClearFailedTodayUpload() async throws {
        let today = protocolSnapshot()
        var historical = today
        historical.day = "2026-01-01"
        historical.generatedAt = protocolReadAt
        let (client, base) = makeClient([
            .response(503, Data("{}".utf8)), .response(404, Data("{}".utf8)),
            .response(200, Data(#"{"status":"ok","apiVersion":1,"snapshotProtocolVersion":2}"#.utf8)),
            .response(200, try receiptJSON(historical))
        ])
        await expectFailure("http503") { _ = try await client.upload(today, base: base) }
        let capabilities = try await client.snapshotProtocol(base: base)
        _ = try await client.upload(historical, base: base, snapshotProtocol: capabilities, asBackfill: true)
        let state = RelayStatusStore.shared.state
        #expect(state.issues[.snapshot]?.code == "http503")
        #expect(state.lastSnapshotAt == nil)
        #expect(state.snapshotGeneratedAt == nil)
        #expect(state.issues[.snapshotBackfill] == nil)
        #expect(state.lastContactAt != nil)
    }

    @Test func successfulBackfillDoesNotReplaceTodayConfirmation() async throws {
        let today = protocolSnapshot()
        var historical = today
        historical.day = "2026-01-01"
        historical.generatedAt = protocolReadAt
        let (client, base) = makeClient([
            .response(200, try receiptJSON(today)),
            .response(200, Data(#"{"status":"ok","apiVersion":1,"snapshotProtocolVersion":2}"#.utf8)),
            .response(200, try receiptJSON(historical))
        ])
        _ = try await client.upload(today, base: base)
        let confirmedAt = RelayStatusStore.shared.state.lastSnapshotAt
        let capabilities = try await client.snapshotProtocol(base: base)
        _ = try await client.upload(historical, base: base, snapshotProtocol: capabilities, asBackfill: true)
        let state = RelayStatusStore.shared.state
        #expect(state.snapshotGeneratedAt == today.generatedAt)
        #expect(state.lastSnapshotAt == confirmedAt)
        #expect(state.issues[.snapshot] == nil)
    }
}
