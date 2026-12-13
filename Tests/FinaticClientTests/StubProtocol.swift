import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import FinaticClient

/// One canned answer: HTTP status/headers/body, or a transport error.
struct Stub: Sendable {
    var status = 200
    var headers: [String: String] = [:]
    var body = ""
    var error: URLError?
}

/// URLProtocol stub: routes by "METHOD path", records every request.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> Stub)?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    static let lock = NSLock()

    static func reset(_ handler: @escaping @Sendable (URLRequest) -> Stub) {
        lock.locked { requests = []; self.handler = handler }
    }

    static var recorded: [URLRequest] { lock.locked { requests } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler = StubProtocol.lock.locked { () -> (@Sendable (URLRequest) -> Stub)? in
            StubProtocol.requests.append(request)
            return StubProtocol.handler
        }
        let stub = handler?(request) ?? Stub(status: 404)
        if let error = stub.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        var headers = stub.headers
        headers["Content-Type"] = headers["Content-Type"] ?? "application/json"
        let response = HTTPURLResponse(url: request.url!, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(stub.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

func envelope(_ data: Any, meta: Any? = nil) -> String {
    let object: [String: Any] = ["success": ["data": data, "meta": meta ?? NSNull()], "error": NSNull(), "trace_id": "t"]
    return String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
}

func header(_ request: URLRequest, _ name: String) -> String? {
    request.value(forHTTPHeaderField: name)
}

final class DelayRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _delays: [TimeInterval] = []
    var delays: [TimeInterval] { lock.locked { _delays } }
    func record(_ d: TimeInterval) { lock.locked { _delays.append(d) } }
}

/// A client whose requests go to StubProtocol; retry sleeps are recorded, not slept.
func makeClient(environment: FinaticClientEnvironment? = nil, maxRetries: Int = 3, recorder: DelayRecorder = DelayRecorder()) -> Finatic {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubProtocol.self]
    let finatic = Finatic(baseURL: "https://api.test", environment: environment, maxRetries: maxRetries,
                          urlSession: URLSession(configuration: config))
    finatic.state.schedule = { delay, work in recorder.record(delay); work() }
    finatic.state.random = { 0.5 }
    return finatic
}

var sessionStart: [String: Any] { ["session_id": "sess_1", "company_id": "co_1", "status": "active", "expires_at": "2026-12-12T13:00:00Z"] }
let accountId = UUID(uuidString: "6f1c2a1e-1111-4222-8333-444455556666")!
