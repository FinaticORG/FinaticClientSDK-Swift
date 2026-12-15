// Hand-written (not generated).

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Errors thrown by the hand-written `Finatic` client.
///
/// Every API failure is `.api`; use the accessors (`status`, `code`, `message`,
/// `field`, `traceId`, `details`, `retryAfter`) instead of matching its payload.
public enum FinaticError: Error, Sendable, Equatable, CustomStringConvertible {
    /// The API answered with an error envelope (`{"error": {...}}`) or a non-2xx status.
    /// `field` names the offending input when the API says so; `details` is the raw
    /// `error.details` map; `retryAfter` is the parsed `Retry-After` in seconds.
    case api(statusCode: Int, code: String?, message: String, traceId: String?,
             field: String? = nil, details: [String: JSONValue]? = nil, retryAfter: TimeInterval? = nil)
    /// No response: connection refused/reset, DNS, timeout, offline.
    case transport(message: String)
    /// The response could not be decoded or is missing a required field.
    case invalidResponse(String)
    /// `startSession` has not been called (or the session was cleared).
    case sessionNotStarted
    /// The API returned a portal URL that is not an absolute URL.
    case invalidPortalURL(String)
    /// The request was rejected locally before sending (for example an empty `Idempotency-Key`).
    case invalidRequest(String)
    /// A realtime failure: a fatal close (`code` "4400"/"4403"), a server error frame
    /// (`invalid_subscription`, `rate_limited`, ...) or a subscription handler that threw.
    case realtime(code: String?, message: String, subscriptionId: String?)

    public var description: String {
        switch self {
        case let .api(status, code, message, _, _, _, _):
            return "Finatic API error \(status)\(code.map { " \($0)" } ?? ""): \(message)"
        case let .transport(message): return "Finatic transport error: \(message)"
        case let .invalidResponse(message): return "Finatic invalid response: \(message)"
        case .sessionNotStarted: return "Finatic session not started; call startSession(oneTimeToken:) first"
        case let .invalidPortalURL(url): return "Finatic returned an invalid portal URL: \(url)"
        case let .invalidRequest(message): return "Finatic invalid request: \(message)"
        case let .realtime(code, message, _): return "Finatic realtime error\(code.map { " \($0)" } ?? ""): \(message)"
        }
    }

    /// HTTP status of an API error (nil for other cases).
    public var status: Int? { if case let .api(status, _, _, _, _, _, _) = self { return status } else { return nil } }
    /// API error code (for example `RATE_LIMITED`).
    public var code: String? {
        switch self {
        case let .api(_, code, _, _, _, _, _), let .realtime(code, _, _): return code
        default: return nil
        }
    }
    /// Human-readable message.
    public var message: String {
        switch self {
        case let .api(_, _, message, _, _, _, _), let .transport(message), let .invalidResponse(message),
             let .invalidPortalURL(message), let .invalidRequest(message), let .realtime(_, message, _): return message
        case .sessionNotStarted: return description
        }
    }
    /// The offending input field, when the API names one.
    public var field: String? { if case let .api(_, _, _, _, field, _, _) = self { return field } else { return nil } }
    /// Request trace id to quote to support.
    public var traceId: String? { if case let .api(_, _, _, traceId, _, _, _) = self { return traceId } else { return nil } }
    /// Raw `error.details` map.
    public var details: [String: JSONValue]? { if case let .api(_, _, _, _, _, details, _) = self { return details } else { return nil } }
    /// `Retry-After` in seconds when the server sent one.
    public var retryAfter: TimeInterval? { if case let .api(_, _, _, _, _, _, retryAfter) = self { return retryAfter } else { return nil } }

    /// Map a generated-client `ErrorResponse` to a `FinaticError`.
    public static func from(_ error: Error) -> FinaticError {
        if let finatic = error as? FinaticError { return finatic }
        guard case let ErrorResponse.error(status, data, response, underlying) = error else {
            return .invalidResponse(String(describing: error))
        }
        if let local = underlying as? FinaticError { return local }
        let retryAfter = FinaticRetryPolicy.parseRetryAfter((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After"))
        if let data, !data.isEmpty,
           let json = try? JSONDecoder().decode([String: JSONValue].self, from: data) {
            var traceId: String?
            if case let .string(value)? = json["trace_id"] { traceId = value }
            if case let .dictionary(body)? = json["error"] {
                return build(status: status, body: body, traceId: traceId, retryAfter: retryAfter)
            }
            if let detail = json["detail"] {
                var message = "request failed"
                var field: String?
                switch detail {
                case let .string(text): message = text
                case let .array(items):
                    if case let .dictionary(first)? = items.first, case let .string(msg)? = first["msg"] { message = msg }
                    field = detailLoc(items)
                default: break
                }
                return .api(statusCode: status, code: nil, message: message, traceId: traceId, field: field, retryAfter: retryAfter)
            }
        }
        if status > 0 {
            return .api(statusCode: status, code: nil, message: HTTPURLResponse.localizedString(forStatusCode: status),
                        traceId: nil, retryAfter: retryAfter)
        }
        if underlying is URLError || status == -1 {
            return .transport(message: underlying.localizedDescription)
        }
        return .invalidResponse(String(describing: underlying))
    }

    /// Throws the typed error when a response envelope carries `error` (use inside a `Finatic.paginate` closure).
    public static func throwIfFailed(_ error: [String: JSONValue]?, traceId: String?) throws {
        if let failure = envelope(error, traceId: traceId) { throw failure }
    }

    static func envelope(_ error: [String: JSONValue]?, traceId: String?, status: Int = 200) -> FinaticError? {
        guard let error else { return nil }
        return build(status: status, body: error, traceId: traceId, retryAfter: nil)
    }

    private static func build(status: Int, body: [String: JSONValue], traceId: String?, retryAfter: TimeInterval?) -> FinaticError {
        var code: String?
        var message = "request failed"
        if case let .string(value)? = body["code"] { code = value }
        if case let .string(value)? = body["message"] { message = value }
        var details: [String: JSONValue]?
        if case let .dictionary(value)? = body["details"] { details = value }
        return .api(statusCode: status, code: code, message: message, traceId: traceId,
                    field: field(in: body, details: details), details: details, retryAfter: retryAfter)
    }

    /// error.field, else error.details.field, else first error.fields[].path, else first error.details.errors[].loc joined by ".", else 422 detail[].loc joined by ".".
    private static func field(in body: [String: JSONValue], details: [String: JSONValue]?) -> String? {
        if case let .string(value)? = body["field"], !value.isEmpty { return value }
        if case let .string(value)? = details?["field"], !value.isEmpty { return value }
        if case let .array(items)? = body["fields"] {
            for item in items {
                if case let .dictionary(entry) = item, case let .string(path)? = entry["path"], !path.isEmpty { return path }
            }
        }
        if case let .array(items)? = details?["errors"], let loc = detailLoc(items) { return loc }
        if case let .array(items)? = details?["detail"] { return detailLoc(items) }
        return nil
    }

    private static func detailLoc(_ items: [JSONValue]) -> String? {
        guard case let .dictionary(first)? = items.first, case let .array(loc)? = first["loc"] else { return nil }
        let parts = loc.map { part -> String in
            switch part {
            case let .string(text): return text
            case let .int(number): return String(number)
            default: return ""
            }
        }
        let joined = parts.joined(separator: ".")
        return joined.isEmpty ? nil : joined
    }
}
