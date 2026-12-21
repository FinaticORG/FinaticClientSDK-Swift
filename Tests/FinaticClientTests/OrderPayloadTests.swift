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
        payload["limitPrice"] = try! XCTUnwrap(JSONValue(decimalString: "187.25"))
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
        XCTAssertEqual((order["limitPrice"] as? NSNumber)?.stringValue, "187.25")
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

    // MARK: COV15-23: helper + Event Contract intent

    private func sent(_ finatic: Finatic) throws -> [String: Any] {
        let request = try XCTUnwrap(StubProtocol.recorded.last)
        return try XCTUnwrap(body(request)["order"] as? [String: Any])
    }

    func testHelperSendsIdempotencyKeyBrokerAndWireAssetType() async throws {
        StubProtocol.reset { _ in okReply() }
        let finatic = makeClient()
        finatic.useSession("sess_1")
        var o = AccountOrderPayload()
        o["assetType"] = .string("EQUITY")
        o["symbol"] = .string("A")
        let result = try await finatic.placeOrder(accountId: accountId, order: o, idempotencyKey: "k1", broker: "alpaca")
        XCTAssertEqual(result.order.orderId, "ord_1")
        let request = try XCTUnwrap(StubProtocol.recorded.last)
        XCTAssertEqual(header(request, "Idempotency-Key"), "k1")
        XCTAssertEqual(try body(request)["broker"] as? String, "alpaca")
        XCTAssertEqual(try sent(finatic)["assetType"] as? String, "equity")
        _ = try await finatic.modifyOrder(accountId: accountId, orderId: "ord_1", changes: o, idempotencyKey: "k2")
        XCTAssertEqual(StubProtocol.recorded.last?.httpMethod, "PATCH")
        _ = try await finatic.cancelOrder(accountId: accountId, orderId: "ord_1", idempotencyKey: "k3")
        XCTAssertEqual(StubProtocol.recorded.last?.httpMethod, "DELETE")
        for blank in ["", "  "] {
            do { _ = try await finatic.placeOrder(accountId: accountId, order: o, idempotencyKey: blank); XCTFail("blank key") } catch FinaticError.invalidRequest {}
        }
    }

    func testEventContractNeedsPositionEffectBeforeAnyRequest() async throws {
        StubProtocol.reset { _ in okReply() }
        let finatic = makeClient()
        finatic.useSession("sess_1")
        let bad: [[String: JSONValue]] = [
            ["assetType": "event_contract"],
            ["assetType": "EVENT_CONTRACT", "positionEffect": "flip"],
            ["asset_type": "Event_Contract", "position_effect": .null],
            ["assetType": "event_contract", "positionEffect": .int(7)],
        ]
        for fields in bad {
            var o = AccountOrderPayload()
            for (k, v) in fields { o[k] = v }
            do { _ = try await finatic.placeOrder(accountId: accountId, order: o, idempotencyKey: "k"); XCTFail("\(fields)") } catch FinaticError.invalidRequest {}
        }
        XCTAssertEqual(StubProtocol.recorded.count, 0)
    }

    func testEventContractIntentGoesOutInWireForm() async throws {
        StubProtocol.reset { _ in okReply() }
        let finatic = makeClient()
        finatic.useSession("sess_1")
        var o = AccountOrderPayload()
        o["assetType"] = .string("EVENT_CONTRACT")
        o["positionEffect"] = .string(" Open ")
        _ = try await finatic.placeOrder(accountId: accountId, order: o, idempotencyKey: "k")
        var s = try sent(finatic)
        XCTAssertEqual(s["assetType"] as? String, "event_contract")
        XCTAssertEqual(s["positionEffect"] as? String, "open")
        var snake = AccountOrderPayload()
        snake["asset_type"] = .string("event_contract")
        snake["position_effect"] = .string("CLOSE")
        _ = try await finatic.modifyOrder(accountId: accountId, orderId: "ord_1", changes: snake, idempotencyKey: "k")
        s = try sent(finatic)
        XCTAssertEqual(s["asset_type"] as? String, "event_contract")
        XCTAssertEqual(s["position_effect"] as? String, "close")
        // other asset types and partial modifies are untouched
        var equity = AccountOrderPayload()
        equity["assetType"] = .string("equity")
        XCTAssertEqual(try FinaticOrders.prepare(equity), equity)
        XCTAssertEqual(try FinaticOrders.prepare(AccountOrderPayload()), AccountOrderPayload())
    }
}

private func okReply() -> Stub {
    Stub(body: envelope(["action": "PLACE", "accepted": true, "order": ["orderId": "ord_1", "accountId": "a", "status": "new"]]))
}
