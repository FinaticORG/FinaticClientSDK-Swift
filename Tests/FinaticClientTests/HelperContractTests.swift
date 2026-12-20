import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import FinaticClient

final class HelperContractTests: XCTestCase {
    // MARK: Errors

    private func failure(status: Int, body: String, headers: [String: String] = [:]) async -> FinaticError? {
        StubProtocol.reset { _ in Stub(status: status, headers: headers, body: body) }
        let finatic = makeClient(maxRetries: 0)
        finatic.useSession("sess_1")
        do { _ = try await finatic.getPortalURL(); return nil } catch { return error as? FinaticError }
    }

    func testEnvelopeCarriesEveryField() async {
        let body = #"{"error":{"type":"validation","code":"INVALID","message":"bad","status":422,"field":"quantity","details":{"min":1}},"trace_id":"tr-1"}"#
        let error = await failure(status: 422, body: body, headers: ["Retry-After": "7"])
        XCTAssertEqual(error?.status, 422)
        XCTAssertEqual(error?.code, "INVALID")
        XCTAssertEqual(error?.message, "bad")
        XCTAssertEqual(error?.field, "quantity")
        XCTAssertEqual(error?.traceId, "tr-1")
        XCTAssertEqual(error?.details, ["min": .int(1)])
        XCTAssertEqual(error?.retryAfter, 7)
    }

    func testFieldFallbackOrder() async {
        var error = await failure(status: 422, body: #"{"error":{"code":"X","message":"m","details":{"field":"a.b"}}}"#)
        XCTAssertEqual(error?.field, "a.b")
        error = await failure(status: 422, body: #"{"error":{"code":"X","message":"m","fields":[{"path":"p1"},{"path":"p2"}]}}"#)
        XCTAssertEqual(error?.field, "p1")
        error = await failure(status: 422, body: #"{"detail":[{"loc":["body","items",0,"qty"],"msg":"required"}]}"#)
        XCTAssertEqual(error?.field, "body.items.0.qty")
        XCTAssertEqual(error?.message, "required")
        error = await failure(status: 400, body: #"{"error":{"code":"X","message":"m"}}"#)
        XCTAssertNil(error?.field)
    }

    func testValidationEnvelopeFieldFromDetailsErrors() async {
        let body = #"{"trace_id":"t1","error":{"type":"VALIDATION","code":"VALIDATION_ERROR","message":"Invalid order payload for broker: assetType: Field required","status":422,"details":{"errors":[{"type":"missing","loc":["assetType"],"msg":"Field required"}]}}}"#
        let error = await failure(status: 422, body: body)
        XCTAssertEqual(error?.field, "assetType")
        XCTAssertEqual(error?.traceId, "t1")
        XCTAssertEqual(error?.status, 422)
    }

    func testNonEnvelopeBodiesStillTyped() async {
        var error = await failure(status: 502, body: "<html>bad gateway</html>")
        XCTAssertEqual(error?.status, 502)
        XCTAssertNotNil(error?.message)
        StubProtocol.reset { _ in Stub(error: URLError(.notConnectedToInternet)) }
        let finatic = makeClient(maxRetries: 0)
        finatic.useSession("sess_1")
        do { _ = try await finatic.getPortalURL(); XCTFail() } catch {
            if case .transport = (error as? FinaticError) {} else { XCTFail("\(error)") }
        }
        error = nil
    }

    // MARK: Retry-After as HTTP date

    func testRetryAfterHTTPDate() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let later = now.addingTimeInterval(12)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let parsed = FinaticRetryPolicy.parseRetryAfter(formatter.string(from: later), now: now)
        XCTAssertEqual(try XCTUnwrap(parsed), 12, accuracy: 0.5)
        XCTAssertEqual(FinaticRetryPolicy.parseRetryAfter("3"), 3)
        XCTAssertNil(FinaticRetryPolicy.parseRetryAfter("soon"))
    }

    func testBackoffBounds() {
        for attempt in 0..<12 {
            let ceiling = min(8, 0.5 * pow(2, Double(attempt)))
            XCTAssertEqual(FinaticRetryPolicy.backoff(attempt: attempt, random: { 1 }), ceiling, accuracy: 1e-9)
            XCTAssertEqual(FinaticRetryPolicy.backoff(attempt: attempt, random: { 0 }), 0)
        }
    }

    // MARK: Environment

    private func environmentHeader(token: String, explicit: FinaticClientEnvironment?) async throws -> (FinaticClientEnvironment?, String?) {
        StubProtocol.reset { _ in Stub(body: envelope(sessionStart)) }
        let finatic = makeClient(environment: explicit)
        try await finatic.startSession(oneTimeToken: token)
        return (finatic.environment, header(StubProtocol.recorded[0], "X-Finatic-Environment"))
    }

    /// One-time tokens are opaque: never guess the environment from them, and send no
    /// header unless asked (the API then uses the session's own environment).
    func testEnvironmentIsExplicitOnly() async throws {
        var result = try await environmentHeader(token: "fntc_sandbox_abc", explicit: nil)
        XCTAssertNil(result.0); XCTAssertNil(result.1)
        result = try await environmentHeader(token: "0b4f2e0e-1111-4222-8333-444455556666", explicit: nil)
        XCTAssertNil(result.0); XCTAssertNil(result.1)
        result = try await environmentHeader(token: "x", explicit: .live)
        XCTAssertEqual(result.0, .live); XCTAssertEqual(result.1, "live")
        result = try await environmentHeader(token: "x", explicit: .sandbox)
        XCTAssertEqual(result.0, .sandbox); XCTAssertEqual(result.1, "sandbox")
    }

    // MARK: Idempotency

    func testEmptyIdempotencyKeyRejectedLocally() async {
        StubProtocol.reset { _ in Stub(body: envelope([:])) }
        let finatic = makeClient()
        finatic.useSession("sess_1")
        for key in ["", "  "] {
            do {
                _ = try await AccountsAPI.cancelOrder(accountId: accountId, orderId: "o1", idempotencyKey: key, apiConfiguration: finatic.configuration)
                XCTFail("sent with blank key")
            } catch {
                guard case .invalidRequest = FinaticError.from(error) else { return XCTFail("\(error)") }
            }
        }
        XCTAssertEqual(StubProtocol.recorded.count, 0)
    }

    func testKeySentAndWriteRetriedOn503() async throws {
        let counter = Counter()
        StubProtocol.reset { _ in counter.next() == 0 ? Stub(status: 503) : Stub(body: envelope(["orderId": "o1"])) }
        let finatic = makeClient()
        finatic.useSession("sess_1")
        let key = Finatic.newIdempotencyKey()
        _ = try? await AccountsAPI.cancelOrder(accountId: accountId, orderId: "o1", idempotencyKey: key, apiConfiguration: finatic.configuration)
        XCTAssertEqual(StubProtocol.recorded.count, 2)
        XCTAssertEqual(header(StubProtocol.recorded[1], "Idempotency-Key"), key)
        XCTAssertNotEqual(Finatic.newIdempotencyKey(), Finatic.newIdempotencyKey())
    }

    // MARK: Generic pagination

    func testPaginateTokenModeOverAnyCall() async throws {
        let rows = try await collect(Finatic.paginate { (token: String?) in
            switch token {
            case nil: return FinaticPage(rows: [1, 2], meta: ["has_more": .bool(true), "next_page_token": .string("a")])
            default: return FinaticPage(rows: [3], meta: ["has_more": .bool(false)])
            }
        })
        XCTAssertEqual(rows, [1, 2, 3])
    }

    func testPaginateThrowsWhenTheTokenIsRepeatedOrEmpty() async throws {
        var seenRows: [Int] = []
        do {
            for try await row in Finatic.paginate({ (token: String?) in
                FinaticPage(rows: [1], meta: ["has_more": .bool(true), "next_page_token": .string("same")])
            }) { seenRows.append(row) }
            XCTFail("expected a stalled-pagination error")
        } catch let error as FinaticError {
            guard case .invalidResponse = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(seenRows, [1, 1])
        do {
            _ = try await collect(Finatic.paginate { (_: String?) in
                FinaticPage(rows: [1], meta: ["has_more": .bool(true), "next_page_token": .string("")])
            })
            XCTFail("expected a stalled-pagination error")
        } catch is FinaticError {}
    }

    func testPaginateOffsetMode() async throws {
        let seen = OffsetLog()
        let rows = try await collect(Finatic.paginate(offset: { (offset: Int) in
            seen.add(offset)
            return offset == 0
                ? FinaticPage(rows: ["a", "b"], meta: ["has_more": .bool(true), "next_offset": .int(2)])
                : FinaticPage(rows: ["c"], meta: ["has_more": .bool(false)])
        }))
        XCTAssertEqual(rows, ["a", "b", "c"])
        XCTAssertEqual(seen.values, [0, 2])
    }

    func testPaginateErrorMidwayIsTyped() async {
        var got: [Int] = []
        do {
            for try await row in Finatic.paginate({ (token: String?) -> FinaticPage<Int> in
                if token != nil { throw FinaticError.api(statusCode: 500, code: "BOOM", message: "x", traceId: "t") }
                return FinaticPage(rows: [1], meta: ["has_more": .bool(true), "next_page_token": .string("n")])
            }) { got.append(row) }
            XCTFail()
        } catch {
            XCTAssertEqual(got, [1])
            XCTAssertEqual((error as? FinaticError)?.code, "BOOM")
        }
    }

    private func collect<T: Sendable>(_ stream: AsyncThrowingStream<T, Error>) async throws -> [T] {
        var out: [T] = []
        for try await row in stream { out.append(row) }
        return out
    }
}

final class OffsetLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [Int] = []
    var values: [Int] { lock.locked { _values } }
    func add(_ v: Int) { lock.locked { _values.append(v) } }
}
