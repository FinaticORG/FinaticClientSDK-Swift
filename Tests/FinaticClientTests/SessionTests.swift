import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import FinaticClient

final class SessionTests: XCTestCase {
    override func setUp() {
        StubProtocol.reset { request in
            switch (request.httpMethod ?? "", request.url!.path) {
            case ("POST", "/api/v1/session/start"):
                guard header(request, "One-Time-Token") == "ott_1" else {
                    return Stub(status: 401, body: #"{"error":{"message":"bad token","code":"unauthorized"},"trace_id":"tr"}"#)
                }
                var data = sessionStart
                if let body = request.httpBody ?? request.httpBodyStream.map(readStream),
                   let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any], let user = json["user_id"] {
                    data["user_id"] = user
                }
                return Stub(body: envelope(data))
            case ("GET", "/api/v1/session/portal"):
                guard header(request, "x-session-id") == "sess_1", header(request, "session-id") == "sess_1" else { return Stub(status: 401) }
                return Stub(body: envelope(["portal_url": "https://connect.finatic.dev/portal/tok?x=1"]))
            case ("GET", "/api/v1/session/sess_1/user"):
                return Stub(body: envelope(["user_id": "user_1"]))
            default:
                return Stub(status: 404)
            }
        }
    }

    func testStartSessionSendsSDKHeadersAndNoAPIKey() async throws {
        let finatic = makeClient(environment: .sandbox)
        let info = try await finatic.startSession(oneTimeToken: "ott_1")
        XCTAssertEqual(info.sessionId, "sess_1")
        XCTAssertFalse(info.authenticated)
        XCTAssertNil(info.userId)
        XCTAssertEqual(finatic.sessionId, "sess_1")
        let request = try XCTUnwrap(StubProtocol.recorded.first)
        XCTAssertEqual(header(request, "X-Finatic-SDK"), "finatic-client-swift/\(FinaticSDK.version)")
        XCTAssertEqual(header(request, "User-Agent"), Finatic.defaultUserAgent)
        XCTAssertEqual(header(request, "X-Finatic-Environment"), "sandbox")
        XCTAssertNil(header(request, "x-api-key"))
    }

    func testAuthenticatedSessionAndUser() async throws {
        let finatic = makeClient()
        let info = try await finatic.startSession(oneTimeToken: "ott_1", userId: "user_1")
        XCTAssertTrue(info.authenticated)
        XCTAssertEqual(info.userId, "user_1")
        let userId = try await finatic.getSessionUser()
        XCTAssertEqual(userId, "user_1")
        XCTAssertEqual(header(StubProtocol.recorded.last!, "x-session-id"), "sess_1")
        XCTAssertEqual(header(StubProtocol.recorded.last!, "User-Agent"), header(StubProtocol.recorded.first!, "User-Agent"))
    }

    func testStartSessionAPIErrorIsTyped() async {
        do {
            try await makeClient().startSession(oneTimeToken: "wrong")
            XCTFail("expected an error")
        } catch let error as FinaticError {
            XCTAssertEqual(error, .api(statusCode: 401, code: "unauthorized", message: "bad token", traceId: "tr", category: "AUTHENTICATION"))
        } catch {
            XCTFail("untyped error \(error)")
        }
    }

    func testPortalURLRequiresSessionAndAppliesOptions() async throws {
        let finatic = makeClient()
        do {
            _ = try await finatic.getPortalURL()
            XCTFail("expected sessionNotStarted")
        } catch let error as FinaticError {
            XCTAssertEqual(error, .sessionNotStarted)
        }
        try await finatic.startSession(oneTimeToken: "ott_1")
        let url = try await finatic.getPortalURL(FinaticPortalOptions(
            theme: "default", brokers: ["alpaca"], kind: "broker", assetClasses: ["equity", "crypto", "equity"],
            capabilities: ["trading"], stage: ["production", "beta"], email: "a+b@c.co", mode: "dark"))
        let items = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(items["x"], "1")
        XCTAssertEqual(items["mode"], "dark")
        XCTAssertEqual(items["theme"], "default")
        XCTAssertEqual(items["type"], "broker")
        XCTAssertEqual(items["asset_classes"], "equity,crypto")
        XCTAssertEqual(items["functional_capabilities"], "trading")
        XCTAssertEqual(items["stage"], "production,beta")
        XCTAssertEqual(items["email"], "a+b@c.co")
        XCTAssertTrue(url.absoluteString.contains("email=a%2Bb%40c.co"))
        XCTAssertEqual(String(data: Data(base64Encoded: items["brokers"]!)!, encoding: .utf8), #"["alpaca"]"#)
    }

    func testCustomThemeAndInvalidURL() throws {
        let url = try FinaticPortalOptions.buildURL("https://connect.finatic.dev/p", options: .init(customTheme: ["primary": .string("#000")]))
        let items = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(items["theme"], "custom")
        XCTAssertEqual(String(data: Data(base64Encoded: items["themeObject"]!)!, encoding: .utf8), ##"{"primary":"#000"}"##)
        XCTAssertThrowsError(try FinaticPortalOptions.buildURL("not a url", options: .init()))
    }
}

func readStream(_ stream: InputStream) -> Data {
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
        let n = stream.read(&buffer, maxLength: buffer.count)
        if n <= 0 { break }
        data.append(buffer, count: n)
    }
    return data
}
