import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import FinaticClient

/// placeOrder / modifyOrder must send the standard order fields and any
/// provider-specific field untouched (AccountOrderPayload is free-form).
final class OrderPayloadTests: XCTestCase {
    private func order() -> AccountOrderPayload {
        var payload = AccountOrderPayload(finaticInstrumentId: "finatic:equity:AAPL")
        payload["symbol"] = .string("AAPL")
        payload["orderType"] = .string("limit")
        payload["type"] = .string("LIMIT")
        payload["quantity"] = .string("1.5")
        payload["side"] = .string("buy")
        payload["limitPrice"] = .double(187.25)
        payload["providerExtra"] = .dictionary(["routing": .string("SMART"), "flags": .array([.int(1), .bool(true)])])
        return payload
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        let data = try XCTUnwrap(request.httpBody ?? request.httpBodyStream.map(readStream))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func assertOrder(_ request: URLRequest, method: String, key: String) throws {
        XCTAssertEqual(request.httpMethod, method)
        XCTAssertEqual(header(request, "Idempotency-Key"), key)
        let json = try body(request)
        XCTAssertEqual(json["broker"] as? String, "alpaca")
        XCTAssertNil(json["paperTradeConfirmed"], "deprecated field must not be sent")
        let order = try XCTUnwrap(json["order"] as? [String: Any])
        XCTAssertEqual(order["finaticInstrumentId"] as? String, "finatic:equity:AAPL")
        XCTAssertEqual(order["symbol"] as? String, "AAPL")
        XCTAssertEqual(order["orderType"] as? String, "limit")
        XCTAssertEqual(order["type"] as? String, "LIMIT")
        XCTAssertEqual(order["quantity"] as? String, "1.5")
        XCTAssertEqual(order["side"] as? String, "buy")
        XCTAssertEqual(order["limitPrice"] as? Double, 187.25)
        let extra = try XCTUnwrap(order["providerExtra"] as? [String: Any])
        XCTAssertEqual(extra["routing"] as? String, "SMART")
        XCTAssertEqual((extra["flags"] as? [Any])?.count, 2)
    }

    func testPlaceAndModifyOrderSendStandardAndProviderFields() async throws {
        let reply = envelope(["action": "PLACE", "accepted": true, "order": ["orderId": "ord_1", "accountId": "a", "status": "pending"]])
        StubProtocol.reset { _ in Stub(body: reply) }
        let finatic = makeClient()
        finatic.useSession("sess_1")
        let request = AccountOrderCommandRequest(broker: "alpaca", order: order())

        _ = try await AccountsAPI.placeOrder(accountId: accountId, idempotencyKey: "place-1",
                                             accountOrderCommandRequest: request, apiConfiguration: finatic.configuration)
        _ = try await AccountsAPI.modifyOrder(accountId: accountId, orderId: "ord_1", idempotencyKey: "modify-1",
                                              accountOrderCommandRequest: request, apiConfiguration: finatic.configuration)

        let recorded = StubProtocol.recorded
        XCTAssertEqual(recorded.count, 2)
        XCTAssertEqual(recorded[0].url?.path, "/api/v1/accounts/\(accountId.uuidString)/orders")
        try assertOrder(recorded[0], method: "POST", key: "place-1")
        XCTAssertEqual(recorded[1].url?.path, "/api/v1/accounts/\(accountId.uuidString)/orders/ord_1")
        try assertOrder(recorded[1], method: "PATCH", key: "modify-1")
    }

    func testProviderFieldsRoundTripThroughDecoding() throws {
        let json = #"{"symbol":"AAPL","side":"buy","quantity":"2","orderType":"market","providerExtra":{"a":1}}"#
        let payload = try JSONDecoder().decode(AccountOrderPayload.self, from: Data(json.utf8))
        XCTAssertEqual(payload["symbol"], .string("AAPL"))
        XCTAssertEqual(payload["providerExtra"], .dictionary(["a": .int(1)]))
        let again = try JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any]
        XCTAssertEqual(again?["orderType"] as? String, "market")
    }
}
