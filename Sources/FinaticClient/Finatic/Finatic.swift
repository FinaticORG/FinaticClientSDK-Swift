// Hand-written (not generated).
//
// Device-side session flow: your backend calls POST /api/v1/session/init with
// the company API key (a Finatic server SDK's getToken) and hands the 90-second
// one-time token to the app. No API key ever lives in the app binary: the
// client spec this SDK is generated from has no x-api-key surface at all.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// `X-Finatic-Environment`: Finatic synthetic data (`sandbox`) or live.
/// Broker paper/sim accounts stay `live`.
public enum FinaticClientEnvironment: String, Sendable {
    case live
    case sandbox
}

/// Result of `startSession`.
public struct FinaticSessionInfo: Sendable, Equatable {
    public let sessionId: String
    public let companyId: String
    /// Set only when `authenticated`.
    public let userId: String?
    public let status: SessionStatus
    /// True for an active session carrying the server-authoritative user id.
    /// Account reads require it.
    public let authenticated: Bool
    public let providedUserIdRejected: Bool
    public let portalConnectionManagementPending: Bool
    public let expiresAt: Date
}

/// Mobile client for Finatic. Holds a session, never an API key.
///
/// ```swift
/// let finatic = Finatic(environment: .sandbox)
/// try await finatic.startSession(oneTimeToken: tokenFromYourBackend)
/// let url = try await finatic.getPortalURL(.init(mode: "dark"))
/// // open url in ASWebAuthenticationSession / SFSafariViewController
/// ```
public final class Finatic: @unchecked Sendable {
    /// Pass as `apiConfiguration:` to call generated operations
    /// (`AccountsAPI.placeOrder(..., apiConfiguration: finatic.configuration)`).
    /// Requests through it carry the SDK header, session and retry policy.
    public let configuration: FinaticAPIConfiguration
    let state: FinaticRequestState
    let lock = NSLock()
    private var _info: FinaticSessionInfo?
    var _realtime: FinaticRealtimeClient?

    public static let defaultBaseURL = "https://api.finatic.dev"

    /// Default User-Agent. It stays constant for the process: sessions are
    /// device-bound (User-Agent, Accept-Language, Sec-CH-UA*).
    public static var defaultUserAgent: String {
        #if os(iOS)
        let platform = "iOS"
        #elseif os(macOS)
        let platform = "macOS"
        #elseif os(tvOS)
        let platform = "tvOS"
        #elseif os(watchOS)
        let platform = "watchOS"
        #elseif os(Linux)
        let platform = "Linux"
        #else
        let platform = "Swift"
        #endif
        return "\(FinaticSDK.headerValue) (\(platform))"
    }

    /// - Parameters:
    ///   - baseURL: API host (default `https://api.finatic.dev`).
    ///   - environment: sent as `X-Finatic-Environment`; omit it and the session's own environment applies (a sandbox session stays sandbox).
    ///   - maxRetries: retries after the first attempt (default 3; 0 disables).
    ///   - timeout: per-request timeout in seconds (default: the URLSession's 60 s).
    ///   - userAgent: keep it stable for the life of a session.
    ///   - urlSession: custom session (tests, proxies); the default is the generated one.
    public init(
        baseURL: String = Finatic.defaultBaseURL,
        environment: FinaticClientEnvironment? = nil,
        maxRetries: Int = FinaticRetryPolicy.defaultMaxRetries,
        timeout: TimeInterval? = nil,
        userAgent: String = Finatic.defaultUserAgent,
        urlSession: URLSessionProtocol? = nil
    ) {
        state = FinaticRequestState(userAgent: userAgent, environment: environment, maxRetries: maxRetries)
        state.timeout = timeout
        let trimmed = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        configuration = FinaticAPIConfiguration(basePath: trimmed, state: state, urlSession: urlSession)
    }

    /// The `environment:` option, or nil when none was given: no `X-Finatic-Environment`
    /// header is sent and the API uses the environment of the session (set by the
    /// company API key that created it). The one-time token does not reveal it.
    public var environment: FinaticClientEnvironment? { state.environment }

    /// A fresh random key for `idempotencyKey:` on `placeOrder` / `modifyOrder` / `cancelOrder`.
    /// Reuse the same key when you retry the same command yourself.
    public static func newIdempotencyKey() -> String { UUID().uuidString.lowercased() }

    /// The current session id (nil before `startSession`).
    public var sessionId: String? { state.sessionId }

    /// The last `startSession` result.
    public var session: FinaticSessionInfo? {
        lock.locked { _info }
    }

    private func setInfo(_ info: FinaticSessionInfo?) {
        lock.locked { _info = info }
    }

    /// Resume a session id persisted in the keychain.
    public func useSession(_ sessionId: String) {
        state.sessionId = sessionId
    }

    /// Forget the session (sign-out).
    public func clearSession() {
        state.sessionId = nil
        setInfo(nil)
        if let realtime = lock.locked({ () -> FinaticRealtimeClient? in defer { _realtime = nil }; return _realtime }) {
            Task { await realtime.close() }
        }
    }

    /// Exchange the backend-issued one-time token for a session. Pass the portal
    /// user id (Connect onSuccess / `account.grant.created`) for an
    /// authenticated session that can read accounts.
    @discardableResult
    public func startSession(oneTimeToken: String, userId: String? = nil) async throws -> FinaticSessionInfo {
        let envelope: SessionResponseDataEnvelope
        do {
            envelope = try await SessionAPI.startSession(
                oneTimeToken: oneTimeToken,
                sessionStartRequest: userId.map { SessionStartRequest(userId: $0) },
                apiConfiguration: configuration)
        } catch {
            throw FinaticError.from(error)
        }
        if let error = FinaticError.envelope(envelope.error, traceId: envelope.traceId) { throw error }
        guard let data = envelope.success?.data, !data.sessionId.isEmpty else {
            throw FinaticError.invalidResponse("session/start returned no session_id")
        }
        let authenticated = data.status == .active && !(data.userId ?? "").isEmpty
        let info = FinaticSessionInfo(
            sessionId: data.sessionId, companyId: data.companyId,
            userId: authenticated ? data.userId : nil, status: data.status,
            authenticated: authenticated,
            providedUserIdRejected: data.providedUserIdRejected ?? false,
            portalConnectionManagementPending: data.portalConnectionManagementPending ?? false,
            expiresAt: data.expiresAt)
        state.sessionId = info.sessionId
        setInfo(info)
        return info
    }

    /// The user bound to the current session.
    public func getSessionUser() async throws -> String {
        guard let sessionId = state.sessionId else { throw FinaticError.sessionNotStarted }
        let envelope: SessionUserResponseEnvelope
        do {
            envelope = try await SessionAPI.getSessionUser(sessionId: sessionId, apiConfiguration: configuration)
        } catch {
            throw FinaticError.from(error)
        }
        if let error = FinaticError.envelope(envelope.error, traceId: envelope.traceId) { throw error }
        guard let userId = envelope.success?.data?.userId else {
            throw FinaticError.invalidResponse("session user response has no user_id")
        }
        return userId
    }

    /// Hosted Connect URL for the current session. Open it in
    /// `ASWebAuthenticationSession` (or a browser tab); treat it as a secret.
    public func getPortalURL(_ options: FinaticPortalOptions = FinaticPortalOptions()) async throws -> URL {
        guard let sessionId = state.sessionId else { throw FinaticError.sessionNotStarted }
        let envelope: PortalUrlResponseEnvelope
        do {
            envelope = try await SessionAPI.getPortalUrl(sessionId: sessionId, apiConfiguration: configuration)
        } catch {
            throw FinaticError.from(error)
        }
        if let error = FinaticError.envelope(envelope.error, traceId: envelope.traceId) { throw error }
        guard let raw = envelope.success?.data?.portalUrl else {
            throw FinaticError.invalidResponse("portal response has no portal_url")
        }
        return try FinaticPortalOptions.buildURL(raw, options: options)
    }
}
