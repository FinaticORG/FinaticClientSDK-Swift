// Hand-written (not generated).

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Errors thrown by the hand-written `Finatic` client.
public enum FinaticError: Error, Sendable, Equatable, CustomStringConvertible {
    /// The API answered with an error envelope (`{"error": {...}}`) or a non-2xx status.
    case api(statusCode: Int, code: String?, message: String, traceId: String?)
    /// No response: connection refused/reset, DNS, timeout, offline.
    case transport(message: String)
    /// The response could not be decoded or is missing a required field.
    case invalidResponse(String)
    /// `startSession` has not been called (or the session was cleared).
    case sessionNotStarted
    /// The API returned a portal URL that is not an absolute URL.
    case invalidPortalURL(String)

    public var description: String {
        switch self {
        case let .api(status, code, message, _):
            return "Finatic API error \(status)\(code.map { " \($0)" } ?? ""): \(message)"
        case let .transport(message): return "Finatic transport error: \(message)"
        case let .invalidResponse(message): return "Finatic invalid response: \(message)"
        case .sessionNotStarted: return "Finatic session not started; call startSession(oneTimeToken:) first"
        case let .invalidPortalURL(url): return "Finatic returned an invalid portal URL: \(url)"
        }
    }

    /// Map a generated-client `ErrorResponse` to a `FinaticError`.
    public static func from(_ error: Error) -> FinaticError {
        if let finatic = error as? FinaticError { return finatic }
        guard case let ErrorResponse.error(status, data, _, underlying) = error else {
            return .invalidResponse(String(describing: error))
        }
        if let data, !data.isEmpty,
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let traceId = json["trace_id"] as? String
            if let body = json["error"] as? [String: Any] {
                return .api(statusCode: status, code: body["code"] as? String,
                            message: body["message"] as? String ?? "request failed", traceId: traceId)
            }
            if let detail = json["detail"] {
                return .api(statusCode: status, code: nil, message: String(describing: detail), traceId: traceId)
            }
        }
        if status > 0 {
            return .api(statusCode: status, code: nil, message: HTTPURLResponse.localizedString(forStatusCode: status), traceId: nil)
        }
        if underlying is URLError || status == -1 {
            return .transport(message: underlying.localizedDescription)
        }
        return .invalidResponse(String(describing: underlying))
    }

    static func envelope(_ error: [String: JSONValue]?, traceId: String?, status: Int = 200) -> FinaticError? {
        guard let error else { return nil }
        var code: String?
        var message = "request failed"
        if case let .string(value)? = error["code"] { code = value }
        if case let .string(value)? = error["message"] { message = value }
        return .api(statusCode: status, code: code, message: message, traceId: traceId)
    }
}
