import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import FinaticClient

final class RetryTests: XCTestCase {
    private func sequence(_ stubs: [Stub]) {
        let counter = Counter()
        StubProtocol.reset { _ in
            let n = counter.next()
            return n < stubs.count ? stubs[n] : Stub(body: envelope(["portal_url": "https://c.finatic.dev/p"]))
        }
    }

    private func portal(_ finatic: Finatic) async throws -> URL {
        finatic.useSession("sess_1")
        return try await finatic.getPortalURL()
    }

    func testGetRetriedOnRetryableStatusesWithFullJitter() async throws {
        for status in [429, 502, 503, 504] {
            let recorder = DelayRecorder()
            sequence([Stub(status: status), Stub(status: status)])
            _ = try await portal(makeClient(recorder: recorder))
            XCTAssertEqual(StubProtocol.recorded.count, 3, "status \(status)")
            XCTAssertEqual(recorder.delays, [0.25, 0.5])
        }
    }

    func testOtherStatusesNotRetried() async {
        sequence([Stub(status: 500)])
        do { _ = try await portal(makeClient()); XCTFail() } catch {
            XCTAssertEqual(StubProtocol.recorded.count, 1)
            XCTAssertEqual((error as? FinaticError)?.status, 500)
        }
    }

    func testUnkeyedWriteNeverRetried() async {
        sequence([Stub(status: 503)])
        do { try await makeClient().startSession(oneTimeToken: "ott"); XCTFail() } catch {
            XCTAssertEqual(StubProtocol.recorded.count, 1)
        }
    }

    func testKeyedWriteRetried() async throws {
        let grant: [String: Any] = ["grantId": "g"]
        sequence([Stub(status: 503), Stub(body: envelope(grant))])
        let finatic = makeClient()
        finatic.useSession("sess_1")
        _ = try? await AccountGrantsAPI.revokeAccountGrant(grantId: accountId, idempotencyKey: "k1", apiConfiguration: finatic.configuration)
        XCTAssertEqual(StubProtocol.recorded.count, 2)
        XCTAssertEqual(header(StubProtocol.recorded[1], "Idempotency-Key"), "k1")
    }

    func testRetryAfterHonoredUpTo60Seconds() async throws {
        let recorder = DelayRecorder()
        sequence([Stub(status: 429, headers: ["Retry-After": "2"])])
        _ = try await portal(makeClient(recorder: recorder))
        XCTAssertEqual(recorder.delays, [2])
        sequence([Stub(status: 429, headers: ["Retry-After": "61"])])
        do { _ = try await portal(makeClient()); XCTFail() } catch {
            XCTAssertEqual(StubProtocol.recorded.count, 1)
        }
    }

    func testMaxRetriesAndDisable() async {
        sequence(Array(repeating: Stub(status: 503), count: 10))
        _ = try? await portal(makeClient(maxRetries: 3))
        XCTAssertEqual(StubProtocol.recorded.count, 4)
        sequence([Stub(status: 503)])
        _ = try? await portal(makeClient(maxRetries: 0))
        XCTAssertEqual(StubProtocol.recorded.count, 1)
    }

    func testTransportErrorsRetried() async throws {
        let recorder = DelayRecorder()
        sequence([Stub(error: URLError(.networkConnectionLost)), Stub(error: URLError(.timedOut))])
        _ = try await portal(makeClient(recorder: recorder))
        XCTAssertEqual(StubProtocol.recorded.count, 3)
        XCTAssertEqual(recorder.delays.count, 2)
        sequence(Array(repeating: Stub(error: URLError(.notConnectedToInternet)), count: 5))
        do { _ = try await portal(makeClient(maxRetries: 1)); XCTFail() } catch let error as FinaticError {
            if case .transport = error {} else { XCTFail("\(error)") }
        }
    }

    func testPermanentNetworkErrorsAreNotRetried() async {
        for code in [URLError.Code.badURL, .secureConnectionFailed, .serverCertificateUntrusted, .cancelled] {
            sequence(Array(repeating: Stub(error: URLError(code)), count: 5))
            do { _ = try await portal(makeClient()); XCTFail("\(code)") } catch {}
            XCTAssertEqual(StubProtocol.recorded.count, 1, "\(code) was retried")
        }
    }

    func testRetryAfterRejectsNonFiniteAndExponentValues() {
        for value in ["nan", "NaN", "inf", "-inf", "infinity", "1e30", "+5", "-5", "0x10"] {
            XCTAssertNil(FinaticRetryPolicy.parseRetryAfter(value), value)
        }
        XCTAssertEqual(FinaticRetryPolicy.parseRetryAfter("1.5"), 1.5)
    }

    func testCancellationIsATransportErrorNotAnInvalidResponse() {
        XCTAssertEqual(FinaticError.from(CancellationError()), .transport(message: "The request was cancelled"))
    }

    func testPolicyHelpers() {
        XCTAssertTrue(FinaticRetryPolicy.isRetryable(method: "GET", headers: [:]))
        XCTAssertFalse(FinaticRetryPolicy.isRetryable(method: "POST", headers: [:]))
        XCTAssertFalse(FinaticRetryPolicy.isRetryable(method: "DELETE", headers: ["Idempotency-Key": "  "]))
        XCTAssertTrue(FinaticRetryPolicy.isRetryable(method: "PATCH", headers: ["idempotency-key": "k"]))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        XCTAssertEqual(FinaticRetryPolicy.parseRetryAfter(formatter.string(from: now.addingTimeInterval(5)), now: now), 5)
        XCTAssertNil(FinaticRetryPolicy.parseRetryAfter("soon"))
        XCTAssertLessThanOrEqual(FinaticRetryPolicy.backoff(attempt: 20, random: { 0.999999 }), FinaticRetryPolicy.maxBackoff)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int { lock.locked { defer { n += 1 }; return n } }
}
