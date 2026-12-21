import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import FinaticClient

/// Shared cross-SDK conformance vectors (`conformance/*.json`, a byte-identical copy of
/// FinaticORG/.github `sdk-conformance/`). A failure here is a behaviour difference from the
/// other SDKs: fix the SDK, never the vector.
private func vectors(_ name: String) -> [String: Any] {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("conformance")
    let data = try! Data(contentsOf: dir.appendingPathComponent("\(name).json"))
    return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
}

private func rows(_ object: [String: Any], _ key: String) -> [[String: Any]] { object[key] as! [[String: Any]] }

private func frameText(_ frame: Any) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: frame), as: UTF8.self)
}

// MARK: Portal URL

final class ConformancePortalTests: XCTestCase {
    private func strings(_ value: Any?) -> [String] { value as? [String] ?? [] }

    private func options(_ o: [String: Any]) -> FinaticPortalOptions {
        FinaticPortalOptions(
            theme: o["theme"] as? String,
            customTheme: (o["custom_theme"] as? [String: String]).map { $0.mapValues { .string($0) } },
            brokers: strings(o["brokers"]), kind: o["kind"] as? String,
            assetClasses: strings(o["asset_classes"]), assetTypes: strings(o["asset_types"]),
            capabilities: strings(o["capabilities"]), stage: strings(o["stage"]),
            email: o["email"] as? String, mode: o["mode"] as? String)
    }

    private func decodedJSON(_ value: String?) -> Any? {
        guard let value, let data = Data(base64Encoded: value) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    func testCases() throws {
        let all = rows(vectors("portal-url"), "cases")
        XCTAssertFalse(all.isEmpty)
        for c in all {
            let name = c["name"] as! String
            let url = try FinaticPortalOptions.buildURL(c["base_url"] as! String, options: options(c["options"] as! [String: Any]))
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ key: String) -> String? { items.first { $0.name == key }?.value }
            let expect = c["expect"] as! [String: Any]
            for (key, expected) in expect["params"] as! [String: String] { XCTAssertEqual(value(key), expected, "\(name): \(key)") }
            for key in expect["absent"] as? [String] ?? [] { XCTAssertNil(value(key), "\(name): \(key) must be absent") }
            for (key, expected) in expect["preserved"] as? [String: String] ?? [:] { XCTAssertEqual(value(key), expected, "\(name): \(key)") }
            if let brokers = expect["brokers_json"] {
                XCTAssertEqual(decodedJSON(value("brokers")) as? NSArray, brokers as? NSArray, name)
            }
            if let theme = expect["theme_object_json"] {
                XCTAssertEqual(decodedJSON(value("themeObject")) as? NSDictionary, theme as? NSDictionary, name)
            }
        }
    }

    func testInvalidBaseURLs() {
        let invalid = rows(vectors("portal-url"), "invalid_base_urls")
        XCTAssertFalse(invalid.isEmpty)
        for c in invalid {
            XCTAssertThrowsError(try FinaticPortalOptions.buildURL(c["base_url"] as! String, options: FinaticPortalOptions()), c["name"] as! String) { error in
                // The portal URL is a secret: it must not reach an error message or log.
                let base = c["base_url"] as! String
                if !base.isEmpty { XCTAssertFalse("\(error) \((error as? FinaticError)?.message ?? "")".contains(base), c["name"] as! String) }
            }
        }
    }
}

// MARK: Errors

final class ConformanceErrorTests: XCTestCase {
    func testCases() throws {
        let all = rows(vectors("errors"), "cases")
        XCTAssertFalse(all.isEmpty)
        for c in all {
            let name = c["name"] as! String
            let status = c["status"] as! Int
            let headers = c["headers"] as? [String: String] ?? [:]
            let data = try JSONSerialization.data(withJSONObject: c["body"] as Any)
            let response = HTTPURLResponse(url: URL(string: "https://api.test/x")!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
            let error = FinaticError.from(ErrorResponse.error(status, data, response, URLError(.badServerResponse)))
            guard case .api = error else { XCTFail("\(name): not an API error: \(error)"); continue }
            let expect = c["expect"] as! [String: Any]
            let actual: [String: Any?] = ["category": error.category, "code": error.code, "status": error.status,
                                          "field": error.field, "trace_id": error.traceId, "retryable": error.retryable]
            for (key, expected) in expect {
                if key == "message" {
                    XCTAssertTrue(error.message.contains(expected as! String), "\(name): message \(error.message)")
                } else if expected is NSNull {
                    XCTAssertNil(actual[key]!, "\(name): \(key)")
                } else {
                    XCTAssertEqual(actual[key]! as? NSObject, expected as? NSObject, "\(name): \(key)")
                }
            }
        }
    }
}

// MARK: Retry and idempotency

final class ConformanceRetryTests: XCTestCase {
    private let retry = vectors("retry")

    private func ms(_ seconds: TimeInterval) -> Int { Int((seconds * 1000 + 1e-6).rounded(.down)) }

    func testConstants() {
        let c = retry["constants"] as! [String: Any]
        XCTAssertEqual(FinaticRetryPolicy.defaultMaxRetries, c["max_retries_default"] as? Int)
        XCTAssertEqual(ms(FinaticRetryPolicy.baseDelay), c["base_delay_ms"] as? Int)
        XCTAssertEqual(ms(FinaticRetryPolicy.maxBackoff), c["max_backoff_ms"] as? Int)
        XCTAssertEqual(ms(FinaticRetryPolicy.retryAfterMax), c["retry_after_max_ms"] as? Int)
        XCTAssertEqual(FinaticRetryPolicy.retryableStatuses, Set(c["retryable_statuses"] as! [Int]))
        XCTAssertEqual(c["idempotency_header"] as? String, "Idempotency-Key")
    }

    func testRetryableRequests() {
        for c in rows(retry, "retryable_requests") {
            let headers = c["headers"] as! [String: String]
            XCTAssertEqual(FinaticRetryPolicy.isRetryable(method: c["method"] as? String, headers: headers), c["expect"] as? Bool, "\(c)")
        }
    }

    func testRetryableStatuses() {
        for c in rows(retry, "retryable_statuses") {
            let status = c["status"] as! Int
            XCTAssertEqual(FinaticRetryPolicy.retryableStatuses.contains(status), c["expect"] as? Bool, "status \(status)")
        }
    }

    func testRetryAfter() {
        let now = ISO8601DateFormatter().date(from: retry["now_utc"] as! String)!
        for c in rows(retry, "retry_after") {
            let parsed = FinaticRetryPolicy.parseRetryAfter(c["value"] as? String, now: now)
            if let expected = c["expect_ms"] as? Int {
                XCTAssertEqual(parsed.map(ms), expected, "Retry-After \(String(describing: c["value"]))")
            } else {
                XCTAssertNil(parsed, "Retry-After \(String(describing: c["value"]))")
            }
        }
    }

    func testBackoff() {
        for c in rows(retry, "backoff") {
            let r = (c["random"] as! NSNumber).doubleValue
            let delay = FinaticRetryPolicy.backoff(attempt: c["attempt"] as! Int, random: { r })
            XCTAssertEqual(ms(delay), c["expect_ms"] as? Int, "attempt \(c["attempt"]!) random \(r)")
        }
    }

    func testIdempotencyKeys() async throws {
        let rules = retry["idempotency"] as! [String: Any]
        let pattern = try NSRegularExpression(pattern: rules["generated_key_pattern"] as! String)
        let keys = Set((0..<50).map { _ in Finatic.newIdempotencyKey() })
        XCTAssertEqual(keys.count, 50)
        for key in keys {
            XCTAssertNotNil(pattern.firstMatch(in: key, range: NSRange(key.startIndex..., in: key)), key)
        }

        // Blank keys are rejected locally on every order helper, before anything is sent.
        XCTAssertEqual(rules["required_for"] as? [String], ["place_order", "modify_order", "cancel_order"])
        StubProtocol.reset { _ in Stub(body: envelope([:])) }
        let finatic = makeClient()
        finatic.useSession("sess_1")
        let request = AccountOrderCommandRequest(broker: "alpaca", order: AccountOrderPayload(finaticInstrumentId: "finatic:equity:AAPL"))
        let config = finatic.configuration
        for key in ["", "  "] {
            let calls: [() async throws -> Void] = [
                { _ = try await AccountsAPI.placeOrder(accountId: accountId, idempotencyKey: key, accountOrderCommandRequest: request, apiConfiguration: config) },
                { _ = try await AccountsAPI.modifyOrder(accountId: accountId, orderId: "o1", idempotencyKey: key, accountOrderCommandRequest: request, apiConfiguration: config) },
                { _ = try await AccountsAPI.cancelOrder(accountId: accountId, orderId: "o1", idempotencyKey: key, apiConfiguration: config) },
            ]
            for call in calls {
                do {
                    try await call()
                    XCTFail("sent with blank key")
                } catch {
                    guard case .invalidRequest = FinaticError.from(error) else { return XCTFail("\(error)") }
                }
            }
        }
        XCTAssertEqual(StubProtocol.recorded.count, 0)
    }
}

// MARK: Pagination

/// Collects what the scripted walk saw; the fetch closure is `@Sendable`, so state lives in a lock-free class
/// that is only touched sequentially by the stream's single task.
private final class PaginationRecorder: @unchecked Sendable {
    var cursors: [Any?] = []
}

private func pageMeta(_ value: Any?) throws -> [String: JSONValue] {
    guard let value, !(value is NSNull) else { return [:] }
    let data = try JSONSerialization.data(withJSONObject: value)
    return try JSONDecoder().decode([String: JSONValue].self, from: data)
}

final class ConformancePaginationTests: XCTestCase {
    private let pagination = vectors("pagination")

    /// Each case drives the generic paginate helpers with scripted pages. A walk that ends on a page with
    /// has_more true and no usable cursor (missing, empty or repeated token; missing or non-advancing
    /// offset) is, per the vector, a stop. Swift throws `invalidResponse("pagination stalled ...")` there
    /// instead (COV15-16: a truncated listing must never look complete); rows and cursors still match the
    /// vector exactly.
    func testCases() async throws {
        for c in rows(pagination, "cases") {
            let name = c["name"] as! String
            let offsetMode = c["mode"] as? String == "offset"
            let pages = c["pages"] as! [[String: Any]]
            let expect = c["expect"] as! [String: Any]
            let recorder = PaginationRecorder()
            let script = PageScript(pages: pages)

            @Sendable func fetch(_ cursor: Any?) async throws -> FinaticPage<String> {
                recorder.cursors.append(cursor)
                let page = try script.next()
                if let error = page["error"] as? [String: Any] {
                    throw FinaticError.api(statusCode: 0, code: error["code"] as? String,
                                           message: error["message"] as! String, traceId: nil)
                }
                return FinaticPage(rows: page["rows"] as? [String] ?? [], meta: try pageMeta(page["meta"]))
            }

            let stream: AsyncThrowingStream<String, Error> = offsetMode
                ? Finatic.paginate(offset: { offset in try await fetch(offset == 0 ? nil : offset) })
                : Finatic.paginate({ token in try await fetch(token) })
            var got: [String] = []
            var failure: FinaticError?
            do {
                for try await row in stream { got.append(row) }
            } catch {
                failure = FinaticError.from(error)
            }

            XCTAssertEqual(got, expect["rows"] as? [String], name)
            let expectedCursors = expect["fetch_cursors"] as! [Any]
            XCTAssertEqual(recorder.cursors.count, expectedCursors.count, "\(name): fetch count")
            for (actual, wanted) in zip(recorder.cursors, expectedCursors) {
                if wanted is NSNull {
                    XCTAssertNil(actual, "\(name): first cursor is absent")
                } else {
                    XCTAssertEqual(actual as? NSObject, wanted as? NSObject, "\(name): cursor")
                }
            }
            let lastMeta = pages[min(script.count, pages.count) - 1]["meta"] as? [String: Any]
            if let code = expect["error_code"] as? String {
                guard case let .api(_, actualCode, _, _, _, _, _, _)? = failure else { XCTFail("\(name): \(String(describing: failure))"); continue }
                XCTAssertEqual(actualCode, code, name)
            } else if lastMeta?["has_more"] as? Bool == true {
                guard case let .invalidResponse(message)? = failure else { XCTFail("\(name): expected a stalled error, got \(String(describing: failure))"); continue }
                XCTAssertTrue(message.hasPrefix("pagination stalled"), name)
            } else {
                XCTAssertNil(failure, name)
            }
        }
    }
}

private final class PageScript: @unchecked Sendable {
    let pages: [[String: Any]]
    private(set) var count = 0
    init(pages: [[String: Any]]) { self.pages = pages }
    func next() throws -> [String: Any] {
        guard count < pages.count else {
            throw FinaticError.invalidResponse("the walk fetched past the scripted pages")
        }
        defer { count += 1 }
        return pages[count]
    }
}

// MARK: Realtime

final class ConformanceRealtimeTests: XCTestCase {
    private let realtime = vectors("realtime")

    private func ms(_ seconds: TimeInterval) -> Int { Int((seconds * 1000 + 1e-6).rounded(.down)) }

    func testConstants() {
        let c = realtime["constants"] as! [String: Any]
        XCTAssertEqual(ms(FinaticRealtimeClient.pingInterval), c["ping_interval_ms"] as? Int)
        XCTAssertEqual(FinaticRealtimeClient.maxMissedPongs, c["max_missed_pongs"] as? Int)
        XCTAssertEqual(ms(FinaticRealtimeClient.backoffBase), c["backoff_base_ms"] as? Int)
        XCTAssertEqual(ms(FinaticRealtimeClient.backoffMax), c["backoff_max_ms"] as? Int)
        XCTAssertEqual(FinaticRealtimeClient.dedupeCapacity, c["dedupe_capacity"] as? Int)
        XCTAssertEqual(FinaticRealtimeClient.fatalTicketStatuses, Set(realtime["fatal_ticket_statuses"] as! [Int]))
        XCTAssertEqual(c["ticket_query_parameter"] as? String, "ticket")
    }

    func testTicketFailures() async {
        for c in rows(realtime, "ticket_failures") {
            let status = c["status"] as! Int
            let h = RealtimeHarness()
            h.tickets = [.failure(FinaticError.api(statusCode: status, code: nil, message: "ticket", traceId: nil)), h.ticket(2)]
            let rt = h.client()
            await rt.subscribe { _ in }
            if c["expect"] as? String == "fail" {
                await eventually("error \(status)") { await rt.status == .error }
                XCTAssertEqual(h.calls, 1, "status \(status)")
                XCTAssertEqual(h.socketCount, 0)
            } else {
                await eventually("backoff \(status)") { h.sleeper.waiting == 1 }
                let state = await rt.status
                XCTAssertEqual(state, .reconnecting, "status \(status)")
                h.sleeper.release()
                await eventually("retry \(status)") { h.socketCount == 1 }
                XCTAssertEqual(h.calls, 2)
            }
            await rt.close()
        }
    }

    /// Open the first socket and drop it with 1006 `times` times, finishing each backoff.
    private func failReconnects(_ h: RealtimeHarness, times: Int) async {
        for n in 0..<times {
            h.socket(n).drop(code: 1006)
            await eventually("reconnect \(n + 1)") { h.sleeper.release(); return h.socketCount == n + 2 }
        }
    }

    func testCloseCodes() async {
        for c in rows(realtime, "close_codes") {
            let code = c["code"] as! Int, attempt = c["attempt"] as! Int, expect = c["expect"] as! String
            let label = "close \(code) at attempt \(attempt)"
            let h = RealtimeHarness()
            let rt = h.client()
            await rt.subscribe { _ in }
            await eventually("socket") { h.socketCount == 1 }
            await failReconnects(h, times: attempt)
            let before = h.calls, sockets = h.socketCount, sleeps = h.sleeper.durations.count
            h.socket(sockets - 1).drop(code: code)
            switch expect {
            case "fail":
                await eventually(label) { await rt.status == .error }
                XCTAssertEqual(h.calls, before, label)
            case "closed":
                await eventually(label) { await rt.status == .closed }
                XCTAssertEqual(h.calls, before, label)
            case "reconnect_now":
                await eventually(label) { h.socketCount == sockets + 1 }
                XCTAssertEqual(h.calls, before + 1, label)
                XCTAssertEqual(h.sleeper.durations.count, sleeps, "\(label): must not back off")
            default:
                await eventually(label) { h.sleeper.durations.count == sleeps + 1 }
                XCTAssertEqual(h.calls, before, label)
                h.sleeper.release()
                await eventually(label) { h.socketCount == sockets + 1 }
                XCTAssertEqual(h.calls, before + 1, label)
            }
            await rt.close()
        }
    }

    func testBackoffCeiling() async {
        for c in rows(realtime, "backoff_ceiling_ms") {
            let attempt = c["attempt"] as! Int, ceiling = c["expect"] as! Int
            let h = RealtimeHarness()
            let rt = h.client()
            await rt.subscribe { _ in }
            await eventually("socket") { h.socketCount == 1 }
            await failReconnects(h, times: attempt)
            let sleeps = h.sleeper.durations.count
            h.socket(h.socketCount - 1).drop(code: 1006)
            await eventually("backoff") { h.sleeper.durations.count == sleeps + 1 }
            // The harness draws random = 0.5, so the wait is half the ceiling.
            XCTAssertEqual(h.sleeper.durations.last!, Double(ceiling) / 2000, accuracy: 1e-9, "attempt \(attempt)")
            await rt.close()
        }
    }

    private func scenario(_ name: String) -> [String: Any] { rows(realtime, "scenarios").first { $0["name"] as? String == name }! }

    private func sameFrames(_ actual: [[String: Any]], _ expected: Any?) -> Bool {
        (actual as NSArray) == (expected as? NSArray)
    }

    func testDedupeAndLastSequence() async {
        let s = scenario("ready then event is delivered once per event id")
        let expect = s["expect"] as! [String: Any]
        let h = RealtimeHarness()
        let rt = h.client()
        let got = Box<[String]>([])
        await rt.subscribe { got.value.append($0.eventId ?? "") }
        await eventually("socket") { h.socketCount == 1 }
        let socket = h.socket(0)
        for frame in s["frames"] as! [Any] { socket.push(frameText(frame)) }
        let deliveredCount = (expect["delivered_event_ids"] as! [String]).count
        await eventually("delivered") { got.value.count == deliveredCount }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(got.value, expect["delivered_event_ids"] as? [String])
        XCTAssertTrue(sameFrames(Array(socket.sent.prefix(1)), expect["first_sent"]), "\(socket.sent)")
        // The last sequence is what a reconnect resumes from.
        socket.drop(code: 1006)
        await eventually("second socket") { h.sleeper.release(); return h.socketCount == 2 }
        h.socket(1).push(frameText(["type": "ready", "latestSequence": 99]))
        await eventually("resume") { h.socket(1).sent(type: "resume").count == 1 }
        XCTAssertEqual(h.socket(1).sent(type: "resume")[0]["fromSequence"] as? Int, expect["last_sequence"] as? Int)
        await rt.close()
    }

    func testReconnectResumesFromLastSequence() async {
        let s = scenario("reconnect resumes from the last sequence")
        let h = RealtimeHarness()
        let rt = h.client()
        await rt.subscribe { _ in }
        await eventually("socket") { h.socketCount == 1 }
        for frame in s["frames_first_socket"] as! [Any] { h.socket(0).push(frameText(frame)) }
        await eventually("open") { await rt.status == .open }
        await eventually("event seen") { h.socket(0).sent(type: "subscribe").count == 1 }
        try? await Task.sleep(nanoseconds: 50_000_000)
        h.socket(0).drop(code: s["close_code"] as! Int)
        await eventually("second socket") { h.sleeper.release(); return h.socketCount == 2 }
        for frame in s["frames_second_socket"] as! [Any] { h.socket(1).push(frameText(frame)) }
        let expected = (s["expect"] as! [String: Any])["second_socket_sent"]
        let expectedCount = (expected as! [Any]).count
        await eventually("second frames") { h.socket(1).sent.count >= expectedCount }
        XCTAssertTrue(sameFrames(h.socket(1).sent, expected), "\(h.socket(1).sent)")
        await rt.close()
    }

    func testResumeGap() async {
        let s = scenario("resume gap tells the app to reload and moves the position to the live sequence")
        let expect = s["expect"] as! [String: Any]
        let gap = expect["gap"] as! [String: Any]
        let h = RealtimeHarness()
        let rt = h.client()
        let gaps = Box<[FinaticRealtimeResumeGap]>([])
        _ = await rt.onResumeGap { gaps.value.append($0) }
        await rt.subscribe { _ in }
        await eventually("socket") { h.socketCount == 1 }
        for frame in s["frames"] as! [Any] { h.socket(0).push(frameText(frame)) }
        await eventually("gap") { gaps.value.count == 1 }
        XCTAssertEqual(gap["action"] as? String, "refresh_via_rest")
        XCTAssertEqual(gaps.value[0], FinaticRealtimeResumeGap(
            fromSequence: gap["fromSequence"] as! Int, earliestSequence: gap["earliestSequence"] as? Int,
            latestSequence: gap["latestSequence"] as! Int))
        h.socket(0).drop(code: 1006)
        await eventually("second socket") { h.sleeper.release(); return h.socketCount == 2 }
        h.socket(1).push(frameText(["type": "ready", "latestSequence": 500]))
        await eventually("resume") { h.socket(1).sent(type: "resume").count == 1 }
        XCTAssertEqual(h.socket(1).sent(type: "resume")[0]["fromSequence"] as? Int, expect["last_sequence"] as? Int)
        await rt.close()
    }
}
