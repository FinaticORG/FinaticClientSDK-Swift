// Hand-written (not generated).

import Foundation

/// Order-body rules shared with the other Finatic SDKs (port of the Node SDK `helpers/orders.ts`):
/// the lowercase asset-type wire contract and local Event Contract validation.
public enum FinaticOrders {
    /// Canonical write-side asset value for Event Contracts (public read enum: `EVENT_CONTRACT`).
    public static let eventContractAssetType = "event_contract"

    /// The canonical lowercase asset types the order API accepts (the wire contract).
    public static let assetTypes: Set<String> = [
        "equity", "equity_option", "crypto", "future", "future_option", "forex", "bond", "cfd", "event_contract",
    ]

    /// The wire value for a known asset type (canonical, or an uppercase read-model name such as `EQUITY`;
    /// `OPTION` is `equity_option`), else nil. Unknown values are sent unchanged: the API stays the authority.
    public static func assetTypeWire(_ value: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.uppercased() == "OPTION" { return "equity_option" }
        let lower = text.lowercased()
        return assetTypes.contains(lower) ? lower : nil
    }

    /// The order as it goes on the wire: a known `assetType` / `asset_type` is rewritten to its lowercase wire
    /// value, and an Event Contract order must carry `positionEffect` (`open` or `close`, any case) or
    /// `FinaticError.invalidRequest` is thrown before anything is sent. Other orders pass through unchanged.
    public static func prepare(_ order: AccountOrderPayload) throws -> AccountOrderPayload {
        var out = try exactAmounts(order)
        for key in ["assetType", "asset_type"] {
            if case let .string(text)? = out[key], let wire = assetTypeWire(text), wire != text {
                out[key] = .string(wire)
            }
        }
        let assetKey = out["assetType"] != nil ? "assetType" : "asset_type"
        guard case let .string(asset)? = out[assetKey],
              asset.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == eventContractAssetType else { return out }
        let effectKey = out["positionEffect"] != nil ? "positionEffect" : "position_effect"
        var effect = ""
        if case let .string(text)? = out[effectKey] { effect = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        guard effect == "open" || effect == "close" else {
            throw FinaticError.invalidRequest("Event Contract orders require positionEffect \"open\" or \"close\"; no request was sent.")
        }
        out[assetKey] = .string(eventContractAssetType)
        out[effectKey] = .string(effect)
        return out
    }
}

extension FinaticOrders {
    private static let decimalKeys: Set<String> = Set(DecimalFields.names.map { $0.replacingOccurrences(of: "_", with: "").lowercased() })

    static func isDecimalField(_ key: String) -> Bool {
        decimalKeys.contains(key.replacingOccurrences(of: "_", with: "").lowercased())
    }

    /// A decimal string under a decimal field name (the shared list) becomes a JSON number with the same digits
    /// (the order schema types amounts as numbers); it is never converted through a `Double`. Nested objects
    /// and arrays are walked.
    static func exactAmounts(_ order: AccountOrderPayload) throws -> AccountOrderPayload {
        var out = order
        for (key, value) in order.additionalProperties { out.additionalProperties[key] = try exactAmount(value, field: key) }
        return out
    }

    private static func exactAmount(_ value: JSONValue, field: String?) throws -> JSONValue {
        switch value {
        case let .string(text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let field, isDecimalField(field), let number = JSONValue(decimalString: trimmed),
               trimmed.range(of: #"^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?$"#, options: .regularExpression) != nil {
                return number
            }
            return value
        case let .array(items):
            return .array(try items.map { try exactAmount($0, field: field) })
        case let .dictionary(fields):
            var out = fields
            for (key, inner) in fields { out[key] = try exactAmount(inner, field: key) }
            return .dictionary(out)
        default:
            return value
        }
    }
}

extension JSONValue {
    /// A native `Double` as a decimal amount, for compatibility (decimal rule, Floats): its shortest round-trip
    /// digits (`0.1` is `0.1`, never `0.1000000000000000055511`), sent as an exact JSON number. `NaN` and infinity
    /// throw `FinaticError.invalidRequest`.
    public static func amount(_ value: Double) throws -> JSONValue {
        guard value.isFinite else { throw FinaticError.invalidRequest("\(value) is not a finite decimal amount") }
        // `Double.description` is the shortest round-trip text; Decimal(string:) reads exponent forms exactly.
        guard let decimal = Decimal(string: "\(value)", locale: Locale(identifier: "en_US_POSIX")) else {
            throw FinaticError.invalidRequest("\(value) is not a decimal amount")
        }
        return .decimal(decimal)
    }

    /// A native `Float` as a decimal amount (its own shortest digits); see ``amount(_:)-(Double)``.
    public static func amount(_ value: Float) throws -> JSONValue {
        guard value.isFinite else { throw FinaticError.invalidRequest("\(value) is not a finite decimal amount") }
        guard let decimal = Decimal(string: "\(value)", locale: Locale(identifier: "en_US_POSIX")) else {
            throw FinaticError.invalidRequest("\(value) is not a decimal amount")
        }
        return .decimal(decimal)
    }
}

extension Finatic {
    private func command(_ envelope: FDXBrokerOrderCommandResultEnvelope) throws -> FDXBrokerOrderCommandResult {
        try FinaticError.throwIfFailed(envelope.error, traceId: envelope.traceId)
        guard let result = envelope.success?.data else { throw FinaticError.invalidResponse("order command returned no result") }
        return result
    }

    private func requireKey(_ key: String) throws {
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw FinaticError.invalidRequest("idempotencyKey is required for account order commands")
        }
    }

    /// Places an order. `order` is sent under `order` with the asset type normalised and Event Contract intent
    /// validated (`FinaticOrders.prepare`). `idempotencyKey` is required and makes the call safe to retry
    /// (`Finatic.newIdempotencyKey()`). Send prices and quantities as `.string("187.25")` or
    /// `JSONValue(decimalString:)`, never as a binary float.
    public func placeOrder(accountId: UUID, order: AccountOrderPayload, idempotencyKey: String, broker: String? = nil) async throws -> FDXBrokerOrderCommandResult {
        try requireKey(idempotencyKey)
        let request = AccountOrderCommandRequest(broker: broker, order: try FinaticOrders.prepare(order))
        do {
            return try command(try await AccountsAPI.placeOrder(accountId: accountId, idempotencyKey: idempotencyKey, accountOrderCommandRequest: request, apiConfiguration: configuration))
        } catch { throw FinaticError.from(error) }
    }

    /// Modifies an open order (fields as in `placeOrder`).
    public func modifyOrder(accountId: UUID, orderId: String, changes: AccountOrderPayload, idempotencyKey: String, broker: String? = nil) async throws -> FDXBrokerOrderCommandResult {
        try requireKey(idempotencyKey)
        let request = AccountOrderCommandRequest(broker: broker, order: try FinaticOrders.prepare(changes))
        do {
            return try command(try await AccountsAPI.modifyOrder(accountId: accountId, orderId: orderId, idempotencyKey: idempotencyKey, accountOrderCommandRequest: request, apiConfiguration: configuration))
        } catch { throw FinaticError.from(error) }
    }

    /// Cancels an order.
    public func cancelOrder(accountId: UUID, orderId: String, idempotencyKey: String, broker: String? = nil) async throws -> FDXBrokerOrderCommandResult {
        try requireKey(idempotencyKey)
        do {
            return try command(try await AccountsAPI.cancelOrder(accountId: accountId, orderId: orderId, idempotencyKey: idempotencyKey, broker: broker, apiConfiguration: configuration))
        } catch { throw FinaticError.from(error) }
    }
}
