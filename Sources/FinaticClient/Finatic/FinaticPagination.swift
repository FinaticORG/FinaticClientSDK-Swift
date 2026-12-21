// Hand-written (not generated).

import Foundation

/// One page of a list call: rows from the envelope's `success.data`, paging
/// hints from `success.meta` (`has_more`, `next_page_token`, `next_offset`).
public struct FinaticPage<Row: Sendable>: Sendable {
    public let rows: [Row]
    public let meta: [String: JSONValue]

    public init(rows: [Row], meta: [String: JSONValue] = [:]) {
        self.rows = rows
        self.meta = meta
    }

    /// A page from a list call whose `success.meta` is the typed `PageMeta`.
    public init(rows: [Row], meta: PageMeta?) {
        var map: [String: JSONValue] = [:]
        if let meta {
            map["has_more"] = .bool(meta.hasMore)
            map["limit"] = .int(meta.limit)
            if let v = meta.nextPageToken { map["next_page_token"] = .string(v) }
            if let v = meta.nextOffset { map["next_offset"] = .int(v) }
            if let v = meta.offset { map["offset"] = .int(v) }
            if let v = meta.cursor { map["cursor"] = .string(v) }
            if let v = meta.syncBatchId { map["sync_batch_id"] = .string(v) }
        }
        self.init(rows: rows, meta: map)
    }
}

extension Finatic {
    typealias Page = FinaticPage

    /// Auto-paginate ANY generated list call that pages by token. `fetch` receives
    /// the `page_token` to send (nil on the first page) and returns one page; the
    /// stream yields rows lazily and stops when `has_more` is false. `has_more` with a
    /// missing, empty or repeated token throws `.api` with code `FinaticError.paginationStalledCode`. Errors surface as `FinaticError`; breaking out of the
    /// loop cancels the in-flight request.
    ///
    /// ```swift
    /// for try await row in Finatic.paginate({ token in
    ///     let r = try await AccountsAPI.listOrders(accountId: id, pageToken: token, apiConfiguration: finatic.configuration)
    ///     try FinaticError.throwIfFailed(r.error, traceId: r.traceId)
    ///     return FinaticPage(rows: r.success?.data ?? [], meta: r.success?.meta)
    /// }) { print(row) }
    /// ```
    public static func paginate<Row: Sendable>(
        _ fetch: @escaping @Sendable (_ pageToken: String?) async throws -> FinaticPage<Row>
    ) -> AsyncThrowingStream<Row, Error> {
        tokenStream(fetch)
    }

    /// Like `paginate(_:)` for calls that page by `offset`: `fetch` receives the offset
    /// (0 on the first page). Stops when `has_more` is false or `next_offset` does not advance.
    public static func paginate<Row: Sendable>(
        offset fetch: @escaping @Sendable (_ offset: Int) async throws -> FinaticPage<Row>
    ) -> AsyncThrowingStream<Row, Error> {
        offsetStream(fetch)
    }

    static func tokenStream<Row: Sendable>(
        _ fetch: @escaping @Sendable (String?) async throws -> FinaticPage<Row>
    ) -> AsyncThrowingStream<Row, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var token: String?
                    var seen = Set<String>()
                    while true {
                        try Task.checkCancellation()
                        let page = try await fetch(token)
                        for row in page.rows { continuation.yield(row) }
                        guard case .bool(true)? = page.meta["has_more"] else { break }
                        // has_more with no usable next token would end the listing early without a word.
                        guard case let .string(next)? = page.meta["next_page_token"], !next.isEmpty, !seen.contains(next), next != token else {
                            throw FinaticError.paginationStalled("has_more is true but next_page_token is missing, empty or repeated")
                        }
                        seen.insert(next)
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

    static func offsetStream<Row: Sendable>(
        _ fetch: @escaping @Sendable (Int) async throws -> FinaticPage<Row>
    ) -> AsyncThrowingStream<Row, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var offset = 0
                    while true {
                        try Task.checkCancellation()
                        let page = try await fetch(offset)
                        for row in page.rows { continuation.yield(row) }
                        guard case .bool(true)? = page.meta["has_more"] else { break }
                        guard case let .int(next)? = page.meta["next_offset"], next > offset else {
                            throw FinaticError.paginationStalled("has_more is true but next_offset is missing or does not advance")
                        }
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
        try FinaticError.throwIfFailed(error, traceId: traceId)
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
            return Page(rows: r.success?.data ?? [], meta: r.success?.meta)
        }
    }

    /// Every position of an account.
    public func positions(accountId: UUID, limit: Int? = nil) -> AsyncThrowingStream<FDXBrokerPosition, Error> {
        let config = configuration
        return Self.tokenStream { token in
            let r = try await AccountsAPI.listPositions(accountId: accountId, limit: limit, pageToken: token, apiConfiguration: config)
            try Self.check(r.error, r.traceId)
            return Page(rows: r.success?.data ?? [], meta: r.success?.meta)
        }
    }

    /// Every balance row of an account.
    public func balances(accountId: UUID, limit: Int? = nil) -> AsyncThrowingStream<[String: JSONValue], Error> {
        let config = configuration
        return Self.tokenStream { token in
            let r = try await AccountsAPI.listBalances(accountId: accountId, limit: limit, pageToken: token, apiConfiguration: config)
            try Self.check(r.error, r.traceId)
            return Page(rows: r.success?.data ?? [], meta: r.success?.meta)
        }
    }

    /// Every transaction of an account.
    public func transactions(accountId: UUID, limit: Int? = nil) -> AsyncThrowingStream<[String: JSONValue], Error> {
        let config = configuration
        return Self.tokenStream { token in
            let r = try await AccountsAPI.listTransactions(accountId: accountId, limit: limit, pageToken: token, apiConfiguration: config)
            try Self.check(r.error, r.traceId)
            return Page(rows: r.success?.data ?? [], meta: r.success?.meta)
        }
    }

    /// Every fill of an order (offset pagination, `limit` <= 1000).
    public func orderFills(accountId: UUID, orderId: String, limit: Int? = nil) -> AsyncThrowingStream<FDXBrokerOrderFill, Error> {
        let config = configuration
        return Self.offsetStream { offset in
            let r = try await AccountsAPI.listOrderFills(accountId: accountId, orderId: orderId, limit: limit,
                                                          offset: offset > 0 ? offset : nil, apiConfiguration: config)
            try Self.check(r.error, r.traceId)
            return Page(rows: r.success?.data ?? [], meta: r.success?.meta)
        }
    }
}
