import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import FinaticClient

// MARK: Fakes (no network)

final class FakeSocket: FinaticRealtimeSocket, @unchecked Sendable {
    enum Item { case text(String), closed(Int) }
    private let lock = NSLock()
    private var _sent: [[String: Any]] = []
    private var _auth: [[String: Any]] = []
    private var _closedWith: Int?
    private let stream: AsyncStream<Item>
    private let continuation: AsyncStream<Item>.Continuation

    init() { (stream, continuation) = AsyncStream<Item>.makeStream() }

    var sent: [[String: Any]] { lock.locked { _sent } }
    /// The first-message auth frames, kept apart from the protocol frames.
    var auth: [[String: Any]] { lock.locked { _auth } }
    var closedWith: Int? { lock.locked { _closedWith } }
    func sent(type: String) -> [[String: Any]] { sent.filter { $0["type"] as? String == type } }

    func send(_ text: String) async throws {
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
        lock.locked { if object["type"] as? String == "auth" { _auth.append(object) } else { _sent.append(object) } }
    }

    func receive() async throws -> String {
        for await item in stream {
            switch item {
            case let .text(text): return text
            case let .closed(code): throw FinaticRealtimeSocketClosed(code: code)
            }
        }
        throw FinaticRealtimeSocketClosed(code: 1006)
    }

    func close(code: Int) async { lock.locked { _closedWith = code }; continuation.finish() }
    func push(_ json: String) { continuation.yield(.text(json)) }
    func drop(code: Int) { continuation.yield(.closed(code)) }
}

final class Sleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [Int: AsyncStream<Void>.Continuation] = [:]
    private var next = 0
    private var _durations: [TimeInterval] = []
    var durations: [TimeInterval] { lock.locked { _durations } }
    var waiting: Int { lock.locked { waiters.count } }

    func sleep(_ seconds: TimeInterval) async throws {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let id = lock.locked { () -> Int in
            next += 1; waiters[next] = continuation; _durations.append(seconds); return next
        }
        continuation.onTermination = { [weak self] _ in self?.lock.locked { self?.waiters[id] = nil } }
        for await _ in stream { break }
        try Task.checkCancellation()
    }

    func release() {
        let all = lock.locked { () -> [AsyncStream<Void>.Continuation] in let w = Array(waiters.values); return w }
        for c in all { c.yield(()); c.finish() }
    }
}

final class RealtimeHarness: @unchecked Sendable {
    let lock = NSLock()
    var sockets: [FakeSocket] = []
    var urls: [URL] = []
    var tickets: [Result<FinaticRealtimeTicket, Error>] = []
    var ticketCalls = 0
    let sleeper = Sleeper()

    func ticket(_ n: Int) -> Result<FinaticRealtimeTicket, Error> { .success(.init(ticket: "tk\(n)", url: "wss://rt.test/ws")) }

    func client() -> FinaticRealtimeClient {
        FinaticRealtimeClient(
            getTicket: { [self] in
                let result = lock.locked { () -> Result<FinaticRealtimeTicket, Error> in
                    ticketCalls += 1
                    return tickets.isEmpty ? ticket(ticketCalls) : tickets.removeFirst()
                }
                return try result.get()
            },
            socketFactory: { [self] url in
                let socket = FakeSocket()
                lock.locked { sockets.append(socket); urls.append(url) }
                return socket
            },
            sleep: { [sleeper] in try await sleeper.sleep($0) },
            random: { 0.5 })
    }

    var calls: Int { lock.locked { ticketCalls } }
    var socketCount: Int { lock.locked { sockets.count } }
    func socket(_ i: Int) -> FakeSocket { lock.locked { sockets[i] } }
}

func eventually(_ message: String = "", timeout: TimeInterval = 3, file: StaticString = #filePath, line: UInt = #line,
                _ condition: @Sendable () async -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await condition() { return }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    XCTFail("timed out: \(message)", file: file, line: line)
}

final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ v: T) { _value = v }
    var value: T { get { lock.locked { _value } } set { lock.locked { _value = newValue } } }
}

private func ready(latest: Int = 0, heartbeat: Int? = nil) -> String {
    var frame: [String: Any] = ["type": "ready", "latestSequence": latest]
    if let heartbeat { frame["heartbeatSeconds"] = heartbeat }
    return String(data: try! JSONSerialization.data(withJSONObject: frame), encoding: .utf8)!
}

private func event(_ seq: Int, id: String, sub: String = "s1") -> String {
    #"{"type":"event","sequence":\#(seq),"subscriptionId":"\#(sub)","event":{"eventId":"\#(id)","eventType":"order.filled","schemaVersion":"v1"}}"#
}

final class RealtimeTests: XCTestCase {
    private func open(_ h: RealtimeHarness, _ rt: FinaticRealtimeClient, latest: Int = 0, heartbeat: Int? = nil,
                      events: [String]? = nil, handler: @escaping FinaticRealtimeClient.Handler = { _ in }) async -> FakeSocket {
        await rt.subscribe(events: events, handler: handler)
        await eventually("socket") { h.socketCount >= 1 }
        let socket = h.socket(h.socketCount - 1)
        socket.push(ready(latest: latest, heartbeat: heartbeat))
        await eventually("open") { await rt.status == .open }
        return socket
    }

    func testTicketUrlSubscribeFrameEventsAndDedupe() async {
        let h = RealtimeHarness()
        let rt = h.client()
        let got = Box<[String]>([])
        let socket = await open(h, rt, events: ["order.filled"]) { got.value.append($0.eventId ?? "") }
        XCTAssertEqual(h.urls[0].absoluteString, "wss://rt.test/ws")
        await eventually("auth frame") { socket.auth.count == 1 }
        XCTAssertEqual(socket.auth[0]["ticket"] as? String, "tk1")
        await eventually("subscribe frame") { socket.sent(type: "subscribe").count == 1 }
        let frame = socket.sent(type: "subscribe")[0]
        XCTAssertEqual(frame["subscriptionId"] as? String, "s1")
        XCTAssertEqual(frame["eventTypes"] as? [String], ["order.filled"])
        XCTAssertNil(frame["accountIds"])
        socket.push(event(1, id: "e1"))
        socket.push(event(2, id: "e1"))
        socket.push(event(3, id: "e2"))
        await eventually("events") { got.value.count == 2 }
        XCTAssertEqual(got.value, ["e1", "e2"])
    }

    func testHandlerExceptionGoesToOnError() async {
        struct Boom: Error {}
        let h = RealtimeHarness()
        let rt = h.client()
        let errors = Box<[FinaticError]>([])
        _ = await rt.onError { errors.value.append($0) }
        let socket = await open(h, rt) { _ in throw Boom() }
        socket.push(event(1, id: "e1"))
        await eventually("error") { errors.value.count == 1 }
        XCTAssertEqual(errors.value[0].code, "handler_error")
        let status = await rt.status
        XCTAssertEqual(status, .open)
    }

    func testReconnectFetchesNewTicketAndResumes() async {
        let h = RealtimeHarness()
        let rt = h.client()
        let got = Box<Int>(0)
        let first = await open(h, rt, latest: 10) { _ in got.value += 1 }
        first.push(event(12, id: "e1"))
        await eventually("event") { got.value == 1 }
        first.drop(code: 1006)
        await eventually("reconnecting") { await rt.status == .reconnecting }
        await eventually("backoff sleep") { h.sleeper.waiting == 1 }
        XCTAssertEqual(h.sleeper.durations.last, 0.25)   // random 0.5 * base 0.5
        h.sleeper.release()
        await eventually("second socket") { h.socketCount == 2 }
        XCTAssertEqual(h.calls, 2)
        XCTAssertEqual(h.urls[1].absoluteString, "wss://rt.test/ws")
        let second = h.socket(1)
        second.push(ready(latest: 20))
        await eventually("resume") { second.sent(type: "resume").count == 1 }
        XCTAssertEqual(second.sent(type: "resume")[0]["fromSequence"] as? Int, 12)
        XCTAssertEqual(second.sent(type: "subscribe").count, 1)
    }

    func testResumeGapNotifies() async {
        let h = RealtimeHarness()
        let rt = h.client()
        let gaps = Box<[FinaticRealtimeResumeGap]>([])
        _ = await rt.onResumeGap { gaps.value.append($0) }
        let socket = await open(h, rt)
        socket.push(#"{"type":"resume_gap","fromSequence":3,"earliestSequence":50,"latestSequence":90}"#)
        await eventually("gap") { gaps.value.count == 1 }
        XCTAssertEqual(gaps.value[0], FinaticRealtimeResumeGap(fromSequence: 3, earliestSequence: 50, latestSequence: 90))
    }

    func testFatalCloseCodesDoNotReconnect() async {
        for code in [4400, 4403] {
            let h = RealtimeHarness()
            let rt = h.client()
            let socket = await open(h, rt)
            socket.drop(code: code)
            await eventually("error") { await rt.status == .error }
            let error = await rt.lastError
            XCTAssertEqual(error?.code, String(code))
            XCTAssertEqual(h.calls, 1)
            XCTAssertEqual(h.sleeper.durations, [30])   // only the ping timer ran
        }
    }

    func testCode4401ReticketsImmediately() async {
        let h = RealtimeHarness()
        let rt = h.client()
        let socket = await open(h, rt)
        socket.drop(code: 4401)
        await eventually("second socket") { h.socketCount == 2 }
        XCTAssertEqual(h.calls, 2)
        XCTAssertFalse(h.sleeper.durations.contains(0.25))
    }

    func testCleanCloseIsClosed() async {
        let h = RealtimeHarness()
        let rt = h.client()
        let socket = await open(h, rt)
        socket.drop(code: 1000)
        await eventually("closed") { await rt.status == .closed }
        XCTAssertEqual(h.calls, 1)
    }

    func testFatalTicketStatusStopsAndOthersBackOff() async {
        let h = RealtimeHarness()
        h.tickets = [.failure(FinaticError.api(statusCode: 403, code: "FORBIDDEN", message: "no", traceId: nil))]
        let rt = h.client()
        await rt.subscribe { _ in }
        await eventually("error") { await rt.status == .error }
        XCTAssertEqual(h.calls, 1)
        XCTAssertEqual(h.socketCount, 0)

        let h2 = RealtimeHarness()
        h2.tickets = [.failure(FinaticError.api(statusCode: 500, code: nil, message: "oops", traceId: nil)), h2.ticket(2)]
        let rt2 = h2.client()
        await rt2.subscribe { _ in }
        await eventually("backoff") { h2.sleeper.waiting == 1 }
        let status = await rt2.status
        XCTAssertEqual(status, .reconnecting)
        h2.sleeper.release()
        await eventually("socket after retry") { h2.socketCount == 1 }
    }

    func testPingTimeoutReconnectsAfterTwoMissedPongs() async {
        let h = RealtimeHarness()
        let rt = h.client()
        let socket = await open(h, rt, heartbeat: 10)
        for expected in 1...2 {
            await eventually("ping timer") { h.sleeper.waiting == 1 }
            XCTAssertEqual(h.sleeper.durations.last, 10)
            h.sleeper.release()
            await eventually("ping \(expected)") { socket.sent(type: "ping").count == expected }
        }
        await eventually("ping timer") { h.sleeper.waiting == 1 }
        h.sleeper.release()
        await eventually("reconnecting") { await rt.status == .reconnecting }
        XCTAssertEqual(socket.sent(type: "ping").count, 2)
    }

    func testPongResetsMissedCount() async {
        let h = RealtimeHarness()
        let rt = h.client()
        let socket = await open(h, rt, heartbeat: 10)
        for round in 1...4 {
            await eventually("timer") { h.sleeper.waiting == 1 }
            h.sleeper.release()
            await eventually("ping") { socket.sent(type: "ping").count == round }
            socket.push(#"{"type":"pong"}"#)
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        let status = await rt.status
        XCTAssertEqual(status, .open)
    }

    func testUnsubscribeAndLastClosesSocket() async {
        let h = RealtimeHarness()
        let rt = h.client()
        let socket = await open(h, rt)
        let second = await rt.subscribe(accounts: ["a1"]) { _ in }
        await eventually("second subscribe") { socket.sent(type: "subscribe").count == 2 }
        XCTAssertEqual(socket.sent(type: "subscribe")[1]["accountIds"] as? [String], ["a1"])
        second.unsubscribe()
        await eventually("unsubscribe") { socket.sent(type: "unsubscribe").count == 1 }
        XCTAssertEqual(socket.sent(type: "unsubscribe")[0]["subscriptionId"] as? String, second.id)
        await rt.close()
        let status = await rt.status
        XCTAssertEqual(status, .closed)
        await eventually("socket closed") { socket.closedWith == 1000 }
    }

    func testInvalidSubscriptionIsReportedAndDropped() async {
        let h = RealtimeHarness()
        let rt = h.client()
        let errors = Box<[FinaticError]>([])
        _ = await rt.onError { errors.value.append($0) }
        let socket = await open(h, rt)
        socket.push(#"{"type":"error","code":"invalid_subscription","message":"bad filter","requestId":"s1"}"#)
        await eventually("error") { errors.value.count == 1 }
        XCTAssertEqual(errors.value[0].code, "invalid_subscription")
        await eventually("closed") { await rt.status == .closed }
    }

    func testResumeGapWithNothingBufferedHasNilEarliest() async {
        let h = RealtimeHarness()
        let rt = h.client()
        let gaps = Box<[FinaticRealtimeResumeGap]>([])
        _ = await rt.onResumeGap { gaps.value.append($0) }
        let socket = await open(h, rt, latest: 3)
        socket.push(#"{"type":"resume_gap","fromSequence":7,"earliestSequence":null,"latestSequence":3,"action":"refresh_via_rest"}"#)
        await eventually("gap") { gaps.value.count == 1 }
        XCTAssertEqual(gaps.value[0], FinaticRealtimeResumeGap(fromSequence: 7, earliestSequence: nil, latestSequence: 3))
        await rt.close()
    }

    func testMalformedFramesAreIgnoredWhole() async {
        let h = RealtimeHarness()
        let rt = h.client()
        let delivered = Box<[Int]>([])
        let gaps = Box<[FinaticRealtimeResumeGap]>([])
        let errors = Box<Int>(0)
        _ = await rt.onResumeGap { gaps.value.append($0) }
        _ = await rt.onError { _ in errors.value += 1 }
        let socket = await open(h, rt, latest: 5) { delivered.value.append($0.sequence) }
        let bad = [
            #"{"type":"event","subscriptionId":"s1"}"#,
            #"{"type":"event","sequence":"x","subscriptionId":"s1","event":{"eventId":"a"}}"#,
            #"{"type":"event","sequence":true,"subscriptionId":"s1","event":{"eventId":"b"}}"#,
            #"{"type":"event","sequence":-1,"subscriptionId":"s1","event":{"eventId":"c"}}"#,
            #"{"type":"event","sequence":1.5,"subscriptionId":"s1","event":{"eventId":"d"}}"#,
            #"{"type":"event","sequence":99,"subscriptionId":"s1","event":"not an object"}"#,
            #"{"type":"event","sequence":98,"event":{"eventId":"e"}}"#,
            #"{"type":"resume_gap","fromSequence":"a","earliestSequence":1,"latestSequence":96}"#,
            #"{"type":"resume_gap","fromSequence":1,"latestSequence":96}"#,
            #"{"type":"resume_gap","fromSequence":1,"earliestSequence":1.5,"latestSequence":96}"#,
            "not json", "[1,2]", #"{"type":"something_new","x":1}"#,
        ]
        for frame in bad { socket.push(frame) }
        socket.push(event(6, id: "good"))
        await eventually("delivered") { delivered.value == [6] }
        XCTAssertTrue(gaps.value.isEmpty)
        XCTAssertEqual(errors.value, 0)
        socket.drop(code: 1006)
        await eventually("second socket") { h.sleeper.release(); return h.socketCount == 2 }
        h.socket(1).push(ready(latest: 200))
        await eventually("resume") { h.socket(1).sent(type: "resume").count == 1 }
        XCTAssertEqual(h.socket(1).sent(type: "resume")[0]["fromSequence"] as? Int, 6)
        await rt.close()
    }

    func testFractionalHeartbeatSeconds() async {
        let h = RealtimeHarness()
        let rt = h.client()
        let socket = await open(h, rt)
        socket.drop(code: 1006)
        await eventually("second socket") { h.sleeper.release(); return h.socketCount == 2 }
        h.socket(1).push(#"{"type":"ready","latestSequence":0,"heartbeatSeconds":0.25}"#)
        await eventually("ping timer") { h.sleeper.durations.contains(0.25) }
        await rt.close()
    }

    func testFramesArePacedToTheReadyLimit() async {
        let h = RealtimeHarness()
        let rt = h.client()
        for _ in 0..<3 { await rt.subscribe { _ in } }
        await eventually("socket") { h.socketCount == 1 }
        let started = Date()
        h.socket(0).push(#"{"type":"ready","latestSequence":0,"heartbeatSeconds":30,"limits":{"maxMessagesPerSecond":2}}"#)
        await eventually("all three subscribes", timeout: 5) { h.socket(0).sent(type: "subscribe").count == 3 }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 1.0, "the third frame waits for the one-second window")
        XCTAssertEqual(h.socket(0).sent(type: "subscribe").compactMap { $0["subscriptionId"] as? String }, ["s1", "s2", "s3"])
        await rt.close()
    }

    func testUnsubscribeFramesKeepCallOrder() async {
        let h = RealtimeHarness()
        let rt = h.client()
        let first = await rt.subscribe { _ in }
        let second = await rt.subscribe { _ in }
        let third = await rt.subscribe { _ in }
        await eventually("socket") { h.socketCount == 1 }
        h.socket(0).push(ready())
        await eventually("open") { await rt.status == .open }
        first.unsubscribe()
        second.unsubscribe()
        await eventually("two unsubscribes") { h.socket(0).sent(type: "unsubscribe").count == 2 }
        XCTAssertEqual(h.socket(0).sent(type: "unsubscribe").compactMap { $0["subscriptionId"] as? String }, ["s1", "s2"])
        third.unsubscribe()
        await eventually("closed") { await rt.status == .closed }
    }

    func testRealtimeRequiresSession() {
        XCTAssertThrowsError(try makeClient().realtime()) { XCTAssertEqual($0 as? FinaticError, .sessionNotStarted) }
    }

    func testTicketRouteUsesSessionAndRetriesNothingUnkeyed() async throws {
        StubProtocol.reset { _ in Stub(body: envelope(["ticket": "tk", "url": "wss://x/ws", "expires_at": "2026-12-12T13:00:00Z"])) }
        let finatic = makeClient()
        finatic.useSession("sess_1")
        let ticket = try await Finatic.fetchTicket(finatic.configuration)
        XCTAssertEqual(ticket, FinaticRealtimeTicket(ticket: "tk", url: "wss://x/ws"))
        let request = StubProtocol.recorded[0]
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/api/v1/realtime/ticket")
        XCTAssertEqual(header(request, "x-session-id"), "sess_1")
    }
}
