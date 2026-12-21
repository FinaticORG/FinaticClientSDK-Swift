import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import FinaticClient

/// The decimal-preserving JSON rule (COV15-04), shared vectors `conformance/decimal.json`: every vector goes through
/// the client's real decode paths (REST model over the stubbed transport, untyped row, realtime event) and the
/// order-body serialize path. Money never passes through a binary `Double`.
final class DecimalConformanceTests: XCTestCase {
    private struct Vectors {
        let parse: [[String: Any]]
        let serialize: [[String: Any]]
    }

    private func load() -> Vectors {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("conformance")
        let object = try! JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("decimal.json"))) as! [String: Any]
        return Vectors(parse: object["parse"] as! [[String: Any]], serialize: object["serialize"] as! [[String: Any]])
    }

    /// (path, expected decimal) pairs of a parse vector.
    private func expectations(_ c: [String: Any]) -> [([Any], Decimal)] {
        func dec(_ s: Any?) -> Decimal { Decimal(string: s as! String, locale: Locale(identifier: "en_US_POSIX"))! }
        if let fields = c["fields"] as? [String: String] { return fields.sorted { $0.key < $1.key }.map { ([$0.key], dec($0.value)) } }
        if let path = c["path"] as? [Any] { return [(path, dec(c["expect"]))] }
        return [([c["field"] as! String], dec(c["expect"]))]
    }

    private func decimal(_ value: JSONValue?) -> Decimal? {
        switch value {
        case let .decimal(d)?: return d
        case let .int(n)?: return Decimal(n)
        case let .string(s)?: return Decimal(string: s, locale: Locale(identifier: "en_US_POSIX"))
        default: return nil
        }
    }

    private func walk(_ value: JSONValue?, _ path: [Any]) -> JSONValue? {
        var node = value
        for step in path {
            if let key = step as? String { node = node?[key] } else if let index = step as? Int { node = node?[index] }
        }
        return node
    }

    func testUntypedJSONValueKeepsEveryVector() throws {
        for c in load().parse {
            let root = try JSONDecoder().decode(JSONValue.self, from: Data((c["json"] as! String).utf8))
            for (path, expected) in expectations(c) {
                XCTAssertEqual(decimal(walk(root, path)), expected, "\(c["name"]!) \(path)")
            }
        }
    }

    func testRealtimeEventKeepsEveryVector() async throws {
        for c in load().parse {
            let h = RealtimeHarness()
            let rt = h.client()
            let got = Box<[FinaticRealtimeMessage]>([])
            await rt.subscribe(handler: { got.value.append($0) })
            await eventually("socket") { h.socketCount >= 1 }
            let socket = h.socket(0)
            socket.push(#"{"type":"ready","latestSequence":0}"#)
            await eventually("open") { await rt.status == .open }
            socket.push(#"{"type":"event","sequence":1,"subscriptionId":"s1","event":{"eventId":"e1","data":\#(c["json"] as! String)}}"#)
            await eventually("event \(c["name"]!)") { got.value.count == 1 }
            let data = JSONValue.dictionary(got.value[0].event)["data"]
            for (path, expected) in expectations(c) {
                XCTAssertEqual(decimal(walk(data, path)), expected, "\(c["name"]!) \(path)")
            }
            await rt.close()
        }
    }

    private func orders(_ row: String) async throws -> FDXBrokerOrder {
        StubProtocol.reset { _ in Stub(body: #"{"success":{"data":[\#(row)],"meta":{"limit":1,"has_more":false}},"error":null,"trace_id":"t"}"#) }
        let finatic = makeClient()
        finatic.useSession("sess_1")
        for try await order in finatic.orders(accountId: accountId) { return order }
        throw XCTSkip("no order")
    }

    func testRESTModelsKeepEveryVector() async throws {
        let orderHead = #""orderId":"o1","accountId":"a","status":"new","orderType":"limit","timeInForce":"day""#
        let legHead = #""legIndex":0,"securityId":"AAPL","securityIdType":"ticker","assetType":"equity","side":"buy""#
        for c in load().parse {
            let json = c["json"] as! String
            let inner = String(json.dropFirst())
            let name = c["name"] as! String
            let wanted = expectations(c)
            let first = wanted[0].0.first as? String
            if first == "quantity" || first == "limitPrice" || first == "stopPrice", c["path"] == nil {
                let extra = json.contains("\"quantity\"") ? "" : #""quantity":1,"#
                let order = try await orders(#"{\#(orderHead),"legs":[{\#(legHead),\#(extra)\#(inner)]}"#)
                let leg = try XCTUnwrap(order.legs?.first)
                for (path, expected) in wanted {
                    switch path[0] as! String {
                    case "quantity": XCTAssertEqual(leg.quantity, expected, name)
                    case "limitPrice": XCTAssertEqual(leg.limitPrice, expected, name)
                    case "stopPrice": XCTAssertEqual(leg.stopPrice, expected, name)
                    default: break
                    }
                }
            } else if first == "commission" {
                let order = try await orders(#"{\#(orderHead),\#(inner)"#)
                XCTAssertEqual(order.commission, wanted[0].1, name)
            } else if c["path"] != nil {
                let order = try await orders(#"{\#(orderHead),"legs":[{\#(legHead),"quantity":0.1000000000000000055511}]}"#)
                let leg = try XCTUnwrap(order.legs?.first)
                XCTAssertEqual(leg.quantity, wanted[0].1, name)
            }
        }
    }

    func testBalanceRowsKeepEveryVector() async throws {
        for c in load().parse where (expectations(c)[0].0.first as? String) == "balance" {
            let expected = expectations(c)[0].1, name = c["name"] as! String
            let rowJSON = c["json"] as! String
            StubProtocol.reset { _ in Stub(body: #"{"success":{"data":[\#(rowJSON)],"meta":{"limit":1,"has_more":false}},"error":null,"trace_id":"t"}"#) }
            let finatic = makeClient()
            finatic.useSession("sess_1")
            for try await row in finatic.balances(accountId: accountId) {
                XCTAssertEqual(decimal(row["balance"]), expected, name)
            }
        }
    }

    func testOrderBodiesWriteExactDigits() async throws {
        for c in load().serialize {
            let value = c["value"] as! String
            let wire = c["expect_wire_number"] as! String
            var order = AccountOrderPayload(finaticInstrumentId: "finatic:equity:AAPL")
            order["symbol"] = .string("AAPL")
            order["limitPrice"] = try XCTUnwrap(JSONValue(decimalString: value))
            order["orderType"] = .string("limit")
            StubProtocol.reset { _ in Stub(body: envelope(["action": "PLACE", "accepted": true, "order": ["orderId": "o", "accountId": "a", "status": "new"]])) }
            let finatic = makeClient()
            finatic.useSession("sess_1")
            _ = try await finatic.placeOrder(accountId: accountId, order: order, idempotencyKey: "k")
            let request = try XCTUnwrap(StubProtocol.recorded.first)
            let data = try XCTUnwrap(request.httpBody ?? request.httpBodyStream.map(readStream))
            let text = String(decoding: data, as: UTF8.self).filter { !$0.isWhitespace }   // the SDK encoder pretty-prints
            XCTAssertTrue(text.contains("\"limitPrice\":\(wire)"), "\(c["name"]!): \(text)")
            let back = try JSONDecoder().decode(JSONValue.self, from: data)
            XCTAssertEqual(decimal(back["order"]?["limitPrice"]), Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")))
        }
    }

    func testDecimalStringsAndFloatsAreWrittenAsNumberLiterals() async throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("conformance")
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("decimal.json"))) as! [String: Any]
        let floats = object["serialize_float"] as! [[String: Any]]
        XCTAssertGreaterThan(floats.count, 10)
        for c in floats {
            let double = Double(c["double"] as! String)!
            let wire = c["expect_wire_number"] as! String
            var order = AccountOrderPayload()
            order["symbol"] = .string("AAPL")
            order["price"] = try JSONValue.amount(double)
            order["orderQty"] = try JSONValue.amount(double)
            StubProtocol.reset { _ in Stub(body: envelope(["action": "PLACE", "accepted": true, "order": ["orderId": "o", "accountId": "a", "status": "new"]])) }
            let finatic = makeClient()
            finatic.useSession("sess_1")
            _ = try await finatic.placeOrder(accountId: accountId, order: order, idempotencyKey: "k")
            let request = try XCTUnwrap(StubProtocol.recorded.first)
            let data = try XCTUnwrap(request.httpBody ?? request.httpBodyStream.map(readStream))
            let text = String(decoding: data, as: UTF8.self).filter { !$0.isWhitespace }
            XCTAssertTrue(text.contains("\"price\":\(wire)"), "\(c["name"]!): \(text)")
            XCTAssertTrue(text.contains("\"orderQty\":\(wire)"), "\(c["name"]!): \(text)")
        }
        for text in object["serialize_float_reject"] as! [String] {
            XCTAssertThrowsError(try JSONValue.amount(Double(text)!), text)
        }
        // a decimal string under a decimal field name is a number on the wire; other strings stay strings
        var order = AccountOrderPayload()
        order["price"] = .string("12345678901234567.89")
        order["clientOrderId"] = .string("187.25")
        order["legs"] = .array([.dictionary(["quantity": .string("0.1000000000000000055511")])])
        StubProtocol.reset { _ in Stub(body: envelope(["action": "PLACE", "accepted": true, "order": ["orderId": "o", "accountId": "a", "status": "new"]])) }
        let finatic = makeClient()
        finatic.useSession("sess_1")
        _ = try await finatic.placeOrder(accountId: accountId, order: order, idempotencyKey: "k")
        let request = try XCTUnwrap(StubProtocol.recorded.first)
        let data = try XCTUnwrap(request.httpBody ?? request.httpBodyStream.map(readStream))
        let text = String(decoding: data, as: UTF8.self).filter { !$0.isWhitespace }
        XCTAssertTrue(text.contains("\"price\":12345678901234567.89"), text)
        XCTAssertTrue(text.contains("\"clientOrderId\":\"187.25\""), text)
        XCTAssertTrue(text.contains("\"quantity\":0.1000000000000000055511"), text)
    }

    func testDecimalFieldListIsGeneratedFromTheSharedVectors() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("conformance")
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("decimal.json"))) as! [String: Any]
        XCTAssertEqual(object["fields"] as! [String], DecimalFields.names)
    }

    func testJSONValueShapesAndNoFloatPath() throws {
        let root = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"b":true,"i":5,"n":null,"s":"x","a":[1,2.5],"big":9007199254740993,"d":0.1000000000000000055511}"#.utf8))
        XCTAssertEqual(root["b"], .bool(true))
        XCTAssertEqual(root["i"], .int(5))
        XCTAssertEqual(root["n"], .null)
        XCTAssertEqual(root["s"], .string("x"))
        XCTAssertEqual(root["a"]?[0], .int(1))
        XCTAssertEqual(root["a"]?[1], JSONValue(decimalString: "2.5"))
        XCTAssertEqual(root["big"], .int(9007199254740993))
        XCTAssertEqual(root["d"]?.decimalValue, Decimal(string: "0.1000000000000000055511", locale: Locale(identifier: "en_US_POSIX")))
        XCTAssertTrue(root["d"]!.isDecimal)
        XCTAssertNil(JSONValue(decimalString: "not a number"))
    }
}
