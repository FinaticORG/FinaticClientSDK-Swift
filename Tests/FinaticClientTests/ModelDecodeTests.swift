import Foundation
import XCTest
@testable import FinaticClient

/// Orders, fills and positions decode with their money values intact, whether the API sends
/// a decimal as a JSON string or a JSON number (COV15-02: these fields used to be empty structs).
final class ModelDecodeTests: XCTestCase {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try CodableHelper().jsonDecoder.decode(type, from: Data(json.utf8))
    }

    func testPositionKeepsQuantityPriceAndValueFromStringsAndNumbers() throws {
        let position = try decode(FDXBrokerPosition.self, """
        {"accountId":"acc_1","connectionId":"conn_1","securityId":"AAPL","securityIdType":"ticker",
         "assetType":"EQUITY","quantity":12.5,"averageBuyPrice":"187.25","currentPrice":190.1,
         "marketValue":"2376.25","costBasis":2340.625,"unrealizedProfitLoss":-0.000000000000000001,
         "status":"OPEN","side":"long"}
        """)
        XCTAssertEqual(position.quantity, Decimal(string: "12.5"))
        XCTAssertEqual(position.averageBuyPrice, Decimal(string: "187.25"))
        XCTAssertEqual(position.currentPrice, Decimal(string: "190.1"))
        XCTAssertEqual(position.marketValue, Decimal(string: "2376.25"))
        XCTAssertEqual(position.costBasis, Decimal(string: "2340.625"))
        XCTAssertEqual(position.unrealizedProfitLoss, Decimal(string: "-0.000000000000000001"))
        XCTAssertEqual(position.assetType, "EQUITY")
        XCTAssertEqual(position.status, "OPEN")
    }

    func testOrderKeepsStatusCommissionAndLegMoney() throws {
        let order = try decode(FDXBrokerOrder.self, """
        {"orderId":"ord_1","accountId":"acc_1","status":"filled","orderType":"limit","timeInForce":"day",
         "commission":0.35,"legs":[{"legIndex":0,"securityId":"AAPL","securityIdType":"ticker",
         "assetType":"equity","side":"buy","quantity":10,"limitPrice":187.25,"filledQuantity":10}]}
        """)
        XCTAssertEqual(order.status, "filled")
        XCTAssertEqual(order.orderType, "limit")
        XCTAssertEqual(order.commission, Decimal(string: "0.35"))
        let leg = try XCTUnwrap(order.legs?.first)
        XCTAssertEqual(leg.quantity, Decimal(10))
        XCTAssertEqual(leg.limitPrice, Decimal(string: "187.25"))
    }

    func testFillKeepsQuantityPriceAndCommission() throws {
        let fill = try decode(FDXBrokerOrderFill.self, """
        {"fillId":"fill_1","orderId":"ord_1","securityId":"AAPL","securityIdType":"ticker","assetType":"equity",
         "side":"buy","quantity":"1.5","price":187.25,"commission":"0.01","executedAt":"2026-12-12T15:00:00Z"}
        """)
        XCTAssertEqual(fill.quantity, Decimal(string: "1.5"))
        XCTAssertEqual(fill.price, Decimal(string: "187.25"))
        XCTAssertEqual(fill.commission, Decimal(string: "0.01"))
    }

    func testDecimalEncodesAsAPlainJSONNumber() throws {
        var leg = try decode(FDXOrderLeg.self, """
        {"legIndex":0,"securityId":"AAPL","securityIdType":"ticker","assetType":"equity","side":"buy","quantity":"1234.5"}
        """)
        XCTAssertEqual(leg.quantity, Decimal(string: "1234.5"))
        leg.limitPrice = Decimal(string: "0.3")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: CodableHelper().jsonEncoder.encode(leg)) as? [String: Any])
        XCTAssertEqual((json["quantity"] as? NSNumber)?.stringValue, "1234.5")
        XCTAssertEqual((json["limitPrice"] as? NSNumber)?.stringValue, "0.3")
    }

    func testBooleanInAStringFieldStillFails() {
        XCTAssertThrowsError(try decode(FDXBrokerOrderFill.self, """
        {"fillId":"fill_1","orderId":"ord_1","securityId":"AAPL","securityIdType":"ticker","assetType":"equity",
         "side":"buy","quantity":true,"price":"1","executedAt":"2026-12-12T15:00:00Z"}
        """))
    }
}
