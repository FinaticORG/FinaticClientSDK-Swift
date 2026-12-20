// Hand-written (not generated).
//
// Every generated call goes through the configuration's interceptor and request
// builder factory, so this is the single choke point for:
// - SDK identification (`X-Finatic-SDK`), a stable User-Agent, the environment
//   header and the session header;
// - retries of idempotent requests on 429/502/503/504 and transport errors.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Retry policy shared by every Finatic SDK.
public enum FinaticRetryPolicy {
    public static let defaultMaxRetries = 3
    /// First backoff ceiling in seconds; doubles per attempt.
    public static let baseDelay: TimeInterval = 0.5
    /// Cap on the exponential backoff ceiling.
    public static let maxBackoff: TimeInterval = 8
    /// The longest Retry-After honored. A longer value ends retrying and the
    /// response is returned as is.
    public static let retryAfterMax: TimeInterval = 60
    public static let retryableStatuses: Set<Int> = [429, 502, 503, 504]

    /// GET/HEAD/OPTIONS always; POST/PUT/PATCH/DELETE only with a non-empty Idempotency-Key.
    public static func isRetryable(method: String?, headers: [String: String]) -> Bool {
        switch (method ?? "GET").uppercased() {
        case "GET", "HEAD", "OPTIONS":
            return true
        case "POST", "PUT", "PATCH", "DELETE":
            let key = headers.first { $0.key.lowercased() == "idempotency-key" }?.value
            return !(key ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        default:
            return false
        }
    }

    /// Network failures worth another attempt.
    static let transientURLErrors: Set<URLError.Code> = [
        .timedOut, .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet,
        .dnsLookupFailed, .cannotFindHost, .resourceUnavailable, .internationalRoamingOff, .dataNotAllowed,
    ]

    /// Seconds a Retry-After value asks for (delta-seconds or HTTP-date); nil when unparseable.
    public static func parseRetryAfter(_ value: String?, now: Date = Date()) -> TimeInterval? {
        guard let text = value?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        // delta-seconds are digits with an optional fraction: "nan", "inf" and "1e30" are not waits.
        if text.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }), let seconds = Double(text), seconds.isFinite { return max(0, seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: text) else { return nil }
        return max(0, date.timeIntervalSince(now))
    }

    /// Full-jitter exponential backoff for retry number `attempt` (0-based).
    public static func backoff(attempt: Int, random: () -> Double) -> TimeInterval {
        let ceiling = min(maxBackoff, baseDelay * pow(2, Double(min(attempt, 10))))
        return random() * ceiling
    }
}

/// Request state shared by every builder of one `Finatic` client.
final class FinaticRequestState: @unchecked Sendable {
    private let lock = NSLock()
    private var _sessionId: String?
    let userAgent: String
    let explicitEnvironment: FinaticClientEnvironment?
    let maxRetries: Int
    var timeout: TimeInterval?
    var schedule: @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void = { delay, work in
        DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: work)
    }
    var random: @Sendable () -> Double = { Double.random(in: 0..<1) }
    var now: @Sendable () -> Date = { Date() }

    init(userAgent: String, environment: FinaticClientEnvironment?, maxRetries: Int) {
        self.userAgent = userAgent
        self.explicitEnvironment = environment
        self.maxRetries = max(0, maxRetries)
    }

    /// The `environment:` option, or nil when the session decides. One-time tokens are
    /// opaque UUIDs, so the environment is never guessed from them.
    var environment: FinaticClientEnvironment? { explicitEnvironment }

    var sessionId: String? {
        get { lock.locked { _sessionId } }
        set { lock.locked { _sessionId = newValue } }
    }
}

/// Generated-API configuration used by `Finatic`. Pass `finatic.configuration`
/// as `apiConfiguration:` to call any generated operation with the session.
public final class FinaticAPIConfiguration: FinaticClientAPIConfiguration, @unchecked Sendable {
    let urlSession: URLSessionProtocol?
    let state: FinaticRequestState

    init(basePath: String, state: FinaticRequestState, urlSession: URLSessionProtocol?) {
        self.urlSession = urlSession
        self.state = state
        super.init(
            basePath: basePath,
            requestBuilderFactory: FinaticRequestBuilderFactory(),
            apiResponseQueue: DispatchQueue(label: "dev.finatic.client.responses", attributes: .concurrent),
            interceptor: FinaticInterceptor(state: state)
        )
    }
}

protocol FinaticAttemptCounting: AnyObject {
    var finaticAttempts: Int { get set }
}

final class FinaticRequestBuilder<T>: URLSessionRequestBuilder<T>, FinaticAttemptCounting, @unchecked Sendable {
    var finaticAttempts = 0
    override func createURLSession() -> URLSessionProtocol {
        (apiConfiguration as? FinaticAPIConfiguration)?.urlSession ?? super.createURLSession()
    }
}

final class FinaticDecodableRequestBuilder<T: Decodable>: URLSessionDecodableRequestBuilder<T>, FinaticAttemptCounting, @unchecked Sendable {
    var finaticAttempts = 0
    override func createURLSession() -> URLSessionProtocol {
        (apiConfiguration as? FinaticAPIConfiguration)?.urlSession ?? super.createURLSession()
    }
}

final class FinaticRequestBuilderFactory: RequestBuilderFactory {
    func getNonDecodableBuilder<T>() -> RequestBuilder<T>.Type { FinaticRequestBuilder<T>.self }
    func getBuilder<T: Decodable>() -> RequestBuilder<T>.Type { FinaticDecodableRequestBuilder<T>.self }
}

final class FinaticInterceptor: OpenAPIInterceptor, @unchecked Sendable {
    let state: FinaticRequestState

    init(state: FinaticRequestState) { self.state = state }

    func intercept<T>(urlRequest: URLRequest, urlSession: URLSessionProtocol, requestBuilder: RequestBuilder<T>, completion: @escaping (Result<URLRequest, Error>) -> Void) {
        var request = urlRequest
        if let timeout = state.timeout { request.timeoutInterval = timeout }
        request.setValue(FinaticSDK.headerValue, forHTTPHeaderField: FinaticSDK.headerName)
        request.setValue(state.userAgent, forHTTPHeaderField: "User-Agent")
        if request.value(forHTTPHeaderField: "X-Finatic-Environment") == nil, let environment = state.environment {
            request.setValue(environment.rawValue, forHTTPHeaderField: "X-Finatic-Environment")
        }
        // A blank key would silently turn a retry-safe write into a non-retried one.
        if let key = request.value(forHTTPHeaderField: "Idempotency-Key"),
           key.trimmingCharacters(in: .whitespaces).isEmpty {
            return completion(.failure(FinaticError.invalidRequest("Idempotency-Key must not be empty")))
        }
        if let sessionId = state.sessionId, request.value(forHTTPHeaderField: "x-session-id") == nil {
            request.setValue(sessionId, forHTTPHeaderField: "x-session-id")
        }
        completion(.success(request))
    }

    func retry<T>(urlRequest: URLRequest, urlSession: URLSessionProtocol, requestBuilder: RequestBuilder<T>, data: Data?, response: URLResponse?, error: Error, completion: @escaping (OpenAPIInterceptorRetry) -> Void) {
        guard let counter = requestBuilder as? FinaticAttemptCounting,
              counter.finaticAttempts < state.maxRetries,
              FinaticRetryPolicy.isRetryable(method: urlRequest.httpMethod, headers: urlRequest.allHTTPHeaderFields ?? [:])
        else { return completion(.dontRetry) }

        var delay: TimeInterval?
        if let http = response as? HTTPURLResponse {
            if FinaticRetryPolicy.retryableStatuses.contains(http.statusCode) {
                let retryAfter = FinaticRetryPolicy.parseRetryAfter(http.value(forHTTPHeaderField: "Retry-After"), now: state.now())
                if let retryAfter {
                    if retryAfter <= FinaticRetryPolicy.retryAfterMax { delay = retryAfter }
                } else {
                    delay = FinaticRetryPolicy.backoff(attempt: counter.finaticAttempts, random: state.random)
                }
            }
        } else if let urlError = error as? URLError, FinaticRetryPolicy.transientURLErrors.contains(urlError.code) {
            // No response at all: connection refused/reset, DNS, timeout, offline. A bad URL or a TLS failure will not heal.
            delay = FinaticRetryPolicy.backoff(attempt: counter.finaticAttempts, random: state.random)
        }
        guard let delay else { return completion(.dontRetry) }
        counter.finaticAttempts += 1
        nonisolated(unsafe) let resume = completion
        state.schedule(delay) { resume(.retry) }
    }
}

extension NSLock {
    /// `NSLocking.withLock` needs iOS 16 / macOS 13; this works on every deployment target.
    func locked<R>(_ body: () throws -> R) rethrows -> R {
        lock()
        defer { unlock() }
        return try body()
    }
}
