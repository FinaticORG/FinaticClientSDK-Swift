// Hand-written (not generated).

import Foundation

extension Finatic {
    struct Page<Row: Sendable>: Sendable {
        let rows: [Row]
        let meta: [String: JSONValue]
    }

    /// Follows `meta.next_page_token` while `meta.has_more`; a repeated token stops.
    static func tokenStream<Row: Sendable>(
        _ fetch: @escaping @Sendable (String?) async throws -> Page<Row>
    ) -> AsyncThrowingStream<Row, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var token: String?
                    while true {
                        try Task.checkCancellation()
                        let page = try await fetch(token)
                        for row in page.rows { continuation.yield(row) }
                        guard case .bool(true)? = page.meta["has_more"],
                              case let .string(next)? = page.meta["next_page_token"],
                              !next.isEmpty, next != token else { break }
                        token = next
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: FinaticError.from(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Follows `meta.next_offset` while `meta.has_more`; a non-advancing offset stops.
    static func offsetStream<Row: Sendable>(
        _ fetch: @escaping @Sendable (Int) async throws -> Page<Row>
    ) -> AsyncThrowingStream<Row, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var offset = 0
                    while true {
                        try Task.checkCancellation()
                        let page = try await fetch(offset)
                        for row in page.rows { continuation.yield(row) }
                        guard case .bool(true)? = page.meta["has_more"],
                              case let .int(next)? = page.meta["next_offset"], next > offset else { break }
                        offset = next
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: FinaticError.from(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func check(_ error: [String: JSONValue]?, _ traceId: String?) throws {
        if let failure = FinaticError.envelope(error, traceId: traceId) { throw failure }
    }

    /// Every order of an account (keyset pagination). `limit` nil uses the API default.
    ///
    /// ```swift
    /// for try await order in finatic.orders(accountId: id) { print(order.orderId) }
    /// ```
    public func orders(accountId: UUID, limit: Int? = nil) -> AsyncThrowingStream<FDXBrokerOrder, Error> {
        let config = configuration
        return Self.tokenStream { token in
            let r = try await AccountsAPI.listOrders(accountId: accountId, limit: limit, pageToken: token, apiConfiguration: config)
            try Self.check(r.error, r.traceId)
            return Page(rows: r.success?.data ?? [], meta: r.success?.meta ?? [:])
        }
    }

    /// Every position of an account.
    public func positions(accountId: UUID, limit: Int? = nil) -> AsyncThrowingStream<FDXBrokerPosition, Error> {
        let config = configuration
        return Self.tokenStream { token in
            let r = try await AccountsAPI.listPositions(accountId: accountId, limit: limit, pageToken: token, apiConfiguration: config)
            try Self.check(r.error, r.traceId)
            return Page(rows: r.success?.data ?? [], meta: r.success?.meta ?? [:])
        }
    }

    /// Every balance row of an account.
    public func balances(accountId: UUID, limit: Int? = nil) -> AsyncThrowingStream<[String: JSONValue], Error> {
        let config = configuration
        return Self.tokenStream { token in
            let r = try await AccountsAPI.listBalances(accountId: accountId, limit: limit, pageToken: token, apiConfiguration: config)
            try Self.check(r.error, r.traceId)
            return Page(rows: r.success?.data ?? [], meta: r.success?.meta ?? [:])
        }
    }

    /// Every transaction of an account.
    public func transactions(accountId: UUID, limit: Int? = nil) -> AsyncThrowingStream<[String: JSONValue], Error> {
        let config = configuration
        return Self.tokenStream { token in
            let r = try await AccountsAPI.listTransactions(accountId: accountId, limit: limit, pageToken: token, apiConfiguration: config)
            try Self.check(r.error, r.traceId)
            return Page(rows: r.success?.data ?? [], meta: r.success?.meta ?? [:])
        }
    }

    /// Every row of `GET /api/v1/accounts/{accountId}/{resource}`.
    public func accountResource(accountId: UUID, resource: String, limit: Int? = nil) -> AsyncThrowingStream<[String: JSONValue], Error> {
        let config = configuration
        return Self.tokenStream { token in
            let r = try await AccountsAPI.getAccountResource(accountId: accountId, resource: resource, limit: limit, pageToken: token, apiConfiguration: config)
            try Self.check(r.error, r.traceId)
            return Page(rows: r.success?.data ?? [], meta: r.success?.meta ?? [:])
        }
    }

    /// Every fill of an order (offset pagination, `limit` <= 1000).
    public func orderFills(accountId: UUID, orderId: String, limit: Int? = nil) -> AsyncThrowingStream<FDXBrokerOrderFill, Error> {
        let config = configuration
        return Self.offsetStream { offset in
            let r = try await AccountsAPI.listOrderFills(accountId: accountId, orderId: orderId, limit: limit,
                                                          offset: offset > 0 ? offset : nil, apiConfiguration: config)
            try Self.check(r.error, r.traceId)
            return Page(rows: r.success?.data ?? [], meta: r.success?.meta ?? [:])
        }
    }
}
