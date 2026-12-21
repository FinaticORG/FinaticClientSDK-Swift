import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import FinaticClient

private func order(_ id: String) -> [String: Any] { ["orderId": id, "accountId": "a", "status": "filled"] }
private func fill(_ id: String) -> [String: Any] {
    ["fillId": id, "orderId": "ord_1", "securityId": "AAPL", "securityIdType": "ticker", "assetType": "equity",
     "side": "buy", "quantity": "1", "price": "10", "executedAt": "2026-12-12T15:00:00Z"]
}

final class PaginationTests: XCTestCase {
    func testOrdersFollowPageToken() async throws {
        StubProtocol.reset { request in
            let token = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "pageToken" }?.value
            switch token {
            case nil: return Stub(body: envelope([order("o1"), order("o2")], meta: ["limit": 2, "has_more": true, "next_page_token": "p2"]))
            case "p2": return Stub(body: envelope([order("o3")], meta: ["limit": 2, "has_more": false]))
            default: return Stub(status: 500)
            }
        }
        var ids: [String] = []
        for try await order in makeClient().orders(accountId: accountId, limit: 2) { ids.append(order.orderId) }
        XCTAssertEqual(ids, ["o1", "o2", "o3"])
        XCTAssertEqual(StubProtocol.recorded.count, 2)
    }

    func testRepeatedTokenThrowsInsteadOfTruncating() async throws {
        StubProtocol.reset { _ in Stub(body: envelope([["id": "t"]], meta: ["limit": 2, "has_more": true, "next_page_token": "same"])) }
        var n = 0
        do {
            for try await _ in makeClient().transactions(accountId: accountId) { n += 1 }
            XCTFail("expected a stalled-pagination error")
        } catch let error as FinaticError {
            guard case .invalidResponse = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(n, 2)
        XCTAssertEqual(StubProtocol.recorded.count, 2)
    }

    func testAlternatingTokensAndMissingTokenThrow() async throws {
        let calls = Counter()
        StubProtocol.reset { _ in
            let token = ["a", "b", "a"][min(calls.next(), 2)]
            return Stub(body: envelope([["id": "t"]], meta: ["limit": 1, "has_more": true, "next_page_token": token]))
        }
        do {
            for try await _ in makeClient().transactions(accountId: accountId) {}
            XCTFail("expected a stalled-pagination error")
        } catch is FinaticError {}
        StubProtocol.reset { _ in Stub(body: envelope([["id": "t"]], meta: ["limit": 1, "has_more": true])) }
        do {
            for try await _ in makeClient().transactions(accountId: accountId) {}
            XCTFail("expected a stalled-pagination error")
        } catch is FinaticError {}
    }

    func testOffsetThatDoesNotAdvanceThrows() async throws {
        StubProtocol.reset { _ in Stub(body: envelope([fill("f1")], meta: ["limit": 1, "has_more": true, "next_offset": 0])) }
        do {
            for try await _ in makeClient().orderFills(accountId: accountId, orderId: "ord_1", limit: 1) {}
            XCTFail("expected a stalled-pagination error")
        } catch is FinaticError {}
    }

    func testOrderFillsFollowOffset() async throws {
        StubProtocol.reset { request in
            let offset = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "offset" }?.value
            if offset == nil || offset == "0" {
                return Stub(body: envelope([fill("f1"), fill("f2")], meta: ["limit": 2, "has_more": true, "next_offset": 2]))
            }
            return Stub(body: envelope([fill("f3")], meta: ["limit": 2, "has_more": false]))
        }
        var ids: [String] = []
        for try await fill in makeClient().orderFills(accountId: accountId, orderId: "ord_1", limit: 2) { ids.append(fill.fillId) }
        XCTAssertEqual(ids, ["f1", "f2", "f3"])
    }

    func testAPIErrorSurfacesAndEarlyBreak() async throws {
        StubProtocol.reset { request in
            if request.url!.path.hasSuffix("/positions") {
                return Stub(status: 403, body: #"{"error":{"message":"no grant","code":"forbidden"},"trace_id":"t"}"#)
            }
            return Stub(body: envelope([["a": "1"], ["a": "2"]], meta: ["limit": 2, "has_more": true, "next_page_token": "n"]))
        }
        let finatic = makeClient()
        do {
            for try await _ in finatic.positions(accountId: accountId) {}
            XCTFail("expected an error")
        } catch let error as FinaticError {
            XCTAssertEqual(error, .api(statusCode: 403, code: "forbidden", message: "no grant", traceId: "t", category: "AUTHORIZATION"))
        }
        var n = 0
        for try await _ in finatic.balances(accountId: accountId) { n += 1; break }
        XCTAssertEqual(n, 1)
    }
}
