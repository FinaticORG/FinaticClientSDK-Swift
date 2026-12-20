// Hand-written (not generated).
//
// Realtime (beta): one shared WebSocket per `Finatic` client, ported from the
// TypeScript client. Opens on the first subscription and closes with the last.
// Realtime is rolling out and may not be enabled on every environment yet: use it
// for live screens, keep webhooks on your backend and REST for the first load and
// for recovery after `onResumeGap`.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// `idle` until the first subscription; `error` after a close that is not retried.
public enum FinaticRealtimeStatus: String, Sendable, Equatable {
    case idle, connecting, open, reconnecting, closed, error
}

/// One delivered frame: the event (the webhook body, `schemaVersion: "v1"`) plus its place in the stream.
public struct FinaticRealtimeMessage: Sendable, Equatable {
    /// Strictly increasing within your scope's stream, with gaps.
    public let sequence: Int
    /// The id of the subscription that matched.
    public let subscriptionId: String
    public let event: [String: JSONValue]

    public var eventId: String? { if case let .string(id)? = event["eventId"] { return id } else { return nil } }
    public var eventType: String? { if case let .string(type)? = event["eventType"] { return type } else { return nil } }
}

/// Missed events could not be replayed: reload accounts, balances, positions and orders through REST.
public struct FinaticRealtimeResumeGap: Sendable, Equatable {
    public let fromSequence: Int
    /// `nil` when the server has nothing buffered.
    public let earliestSequence: Int?
    public let latestSequence: Int
}

/// Returned by `subscribe`. The socket closes with the last subscription.
public struct FinaticRealtimeSubscription: Sendable {
    public let id: String
    let remove: @Sendable () -> Void
    public func unsubscribe() { remove() }
}

/// A one-time ticket from `POST /api/v1/realtime/ticket` (valid 30 seconds, one connection).
public struct FinaticRealtimeTicket: Sendable, Equatable {
    public let ticket: String
    public let url: String
    public init(ticket: String, url: String) { self.ticket = ticket; self.url = url }
}

/// A text WebSocket. Inject your own (or a fake in tests) through `FinaticRealtimeSocketFactory`.
public protocol FinaticRealtimeSocket: Sendable {
    func send(_ text: String) async throws
    /// The next text frame. Throws `FinaticRealtimeSocketClosed` once the socket is closed.
    func receive() async throws -> String
    func close(code: Int) async
}

/// Thrown by `FinaticRealtimeSocket.receive` when the connection ended; `1006` when no code is known.
public struct FinaticRealtimeSocketClosed: Error, Sendable, Equatable {
    public let code: Int
    public init(code: Int) { self.code = code }
}

public typealias FinaticRealtimeSocketFactory = @Sendable (URL) async throws -> any FinaticRealtimeSocket

/// Default socket: `URLSessionWebSocketTask`.
final class FinaticURLSessionSocket: FinaticRealtimeSocket, @unchecked Sendable {
    // The session must outlive the task: if it is released first, URLSession drops the TCP
    // connection without the close handshake and the server sees 1006 instead of our 1000.
    private let session = URLSession(configuration: .ephemeral)
    private let task: URLSessionWebSocketTask

    init(url: URL) {
        task = session.webSocketTask(with: url)
        task.resume()
    }

    func send(_ text: String) async throws { try await task.send(.string(text)) }

    func receive() async throws -> String {
        do {
            switch try await task.receive() {
            case let .string(text): return text
            case let .data(data): return String(decoding: data, as: UTF8.self)
            @unknown default: return ""
            }
        } catch {
            let code = task.closeCode.rawValue
            throw FinaticRealtimeSocketClosed(code: code > 0 ? code : 1006)
        }
    }

    func close(code: Int) async {
        task.cancel(with: URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure, reason: nil)
        // The close frame is flushed asynchronously: wait (at most 1 s) for the close handshake to end
        // before the session is released, or the server sees the TCP connection drop (1006).
        for _ in 0..<20 where task.state != .completed {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        session.finishTasksAndInvalidate()
    }
}

/// Ids of subscriptions whose `unsubscribe()` ran, in call order.
private final class RemovalQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: [String] = []
    func push(_ id: String) { lock.locked { ids.append(id) } }
    func drain() -> [String] { lock.locked { let all = ids; ids = []; return all } }
}

/// Get one with `finatic.realtime()`.
public actor FinaticRealtimeClient {
    public static let pingInterval: TimeInterval = 30
    public static let maxMissedPongs = 2
    public static let backoffBase: TimeInterval = 0.5
    public static let backoffMax: TimeInterval = 30
    static let dedupeCapacity = 1000
    /// Frames per second the server accepts when `ready` carries no `limits.maxMessagesPerSecond`.
    static let defaultMessagesPerSecond = 10
    /// Added to the one-second window so a frame never lands inside the server's window.
    static let pacingMargin: TimeInterval = 0.05
    static let fatalTicketStatuses: Set<Int> = [400, 401, 403, 404, 422]

    public typealias Handler = @Sendable (FinaticRealtimeMessage) throws -> Void

    private struct Active {
        let id: String
        let events: [String]?
        let accounts: [String]?
        let handler: Handler
    }

    private let getTicket: @Sendable () async throws -> FinaticRealtimeTicket
    private let socketFactory: FinaticRealtimeSocketFactory
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let random: @Sendable () -> Double
    private let pendingRemovals = RemovalQueue()

    private var subscriptions: [String: Active] = [:]
    private var order: [String] = []
    private var statusListeners: [Int: @Sendable (FinaticRealtimeStatus, FinaticError?) -> Void] = [:]
    private var errorListeners: [Int: @Sendable (FinaticError) -> Void] = [:]
    private var gapListeners: [Int: @Sendable (FinaticRealtimeResumeGap) -> Void] = [:]
    private var nextListener = 0
    private var seen: Set<String> = []
    private var seenOrder: [String] = []

    public private(set) var status: FinaticRealtimeStatus = .idle
    public private(set) var lastError: FinaticError?

    private var socket: (any FinaticRealtimeSocket)?
    private var outbox: AsyncStream<String>.Continuation?
    private var ready = false
    private var generation = 0
    private var attempt = 0
    private var nextSubscriptionId = 1
    private var lastSequence: Int?
    private var pendingPings = 0
    private var messagesPerSecond = FinaticRealtimeClient.defaultMessagesPerSecond
    private var tasks: [Task<Void, Never>] = []
    private var pingTask: Task<Void, Never>?
    private var pumpTask: Task<Void, Never>?

    /// - Parameters:
    ///   - getTicket: fetches a fresh one-time ticket; called on every connect.
    ///   - socketFactory: opens the WebSocket for a URL; defaults to `URLSessionWebSocketTask`.
    public init(getTicket: @escaping @Sendable () async throws -> FinaticRealtimeTicket,
                socketFactory: FinaticRealtimeSocketFactory? = nil) {
        self.init(getTicket: getTicket, socketFactory: socketFactory,
                  sleep: { try await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1_000_000_000)) },
                  random: { Double.random(in: 0..<1) })
    }

    init(getTicket: @escaping @Sendable () async throws -> FinaticRealtimeTicket,
         socketFactory: FinaticRealtimeSocketFactory?,
         sleep: @escaping @Sendable (TimeInterval) async throws -> Void,
         random: @escaping @Sendable () -> Double) {
        self.getTicket = getTicket
        self.socketFactory = socketFactory ?? { url in FinaticURLSessionSocket(url: url) }
        self.sleep = sleep
        self.random = random
    }

    // MARK: Public API

    /// Subscribe for the signed-in end user. `events` and `accounts` are optional filters
    /// (nil = all). Opens the socket if it is not open. A handler that throws is reported to `onError`.
    @discardableResult
    public func subscribe(events: [String]? = nil, accounts: [String]? = nil,
                          handler: @escaping Handler) -> FinaticRealtimeSubscription {
        let id = "s\(nextSubscriptionId)"
        nextSubscriptionId += 1
        subscriptions[id] = Active(id: id, events: events, accounts: accounts, handler: handler)
        order.append(id)
        if ready {
            sendSubscribe(subscriptions[id]!)
        } else if status == .idle || status == .closed || status == .error {
            startConnect()
        }
        let removals = pendingRemovals
        return FinaticRealtimeSubscription(id: id, remove: { [weak self] in
            // `unsubscribe()` is synchronous: queue the id, then drain in call order (separate Tasks may start in any order).
            removals.push(id)
            guard let self else { return }
            Task { await self.drainRemovals() }
        })
    }

    /// Connection state changes. Returns a function that removes the listener.
    public func onStatusChange(_ listener: @escaping @Sendable (FinaticRealtimeStatus, FinaticError?) -> Void) -> @Sendable () -> Void {
        let id = takeListenerId()
        statusListeners[id] = listener
        return { [weak self] in if let self { Task { await self.removeListener(id) } } }
    }

    /// Server error frames and handler exceptions.
    public func onError(_ listener: @escaping @Sendable (FinaticError) -> Void) -> @Sendable () -> Void {
        let id = takeListenerId()
        errorListeners[id] = listener
        return { [weak self] in if let self { Task { await self.removeListener(id) } } }
    }

    /// Missed events cannot be replayed: reload state through REST.
    public func onResumeGap(_ listener: @escaping @Sendable (FinaticRealtimeResumeGap) -> Void) -> @Sendable () -> Void {
        let id = takeListenerId()
        gapListeners[id] = listener
        return { [weak self] in if let self { Task { await self.removeListener(id) } } }
    }

    /// Drop every subscription and close the socket.
    public func close() {
        subscriptions = [:]
        order = []
        closeAll()
    }

    // MARK: Listeners

    private func takeListenerId() -> Int { nextListener += 1; return nextListener }

    private func removeListener(_ id: Int) {
        statusListeners[id] = nil
        errorListeners[id] = nil
        gapListeners[id] = nil
    }

    private func setStatus(_ new: FinaticRealtimeStatus, error: FinaticError? = nil) {
        lastError = error
        if new == status && error == nil { return }
        status = new
        for listener in statusListeners.values { listener(new, error) }
    }

    private func emitError(_ error: FinaticError) {
        for listener in errorListeners.values { listener(error) }
    }

    // MARK: Lifecycle

    private func drainRemovals() {
        for id in pendingRemovals.drain() { unsubscribe(id) }
    }

    private func unsubscribe(_ id: String) {
        guard subscriptions.removeValue(forKey: id) != nil else { return }
        order.removeAll { $0 == id }
        if subscriptions.isEmpty {
            closeAll()
        } else if ready {
            send(["type": "unsubscribe", "subscriptionId": id])
        }
    }

    private func closeAll() {
        teardown(flush: true)
        attempt = 0
        lastSequence = nil
        seen = []
        seenOrder = []
        setStatus(.closed)
    }

    /// - Parameter flush: the client is closing the socket itself (not replacing a failed one), so frames already
    ///   queued (an `unsubscribe` just before the last one) are sent before the close frame.
    private func teardown(flush: Bool = false) {
        generation += 1
        ready = false
        // The read loop is parked in URLSessionWebSocketTask.receive(), which is cancellation-aware:
        // cancelling its Task cancels the socket task without a close frame (the server sees 1006).
        // So the read loop is cancelled only after the socket has been closed with its code.
        let readers = tasks
        tasks = []
        pingTask?.cancel()
        pingTask = nil
        let sender = pumpTask
        pumpTask = nil
        if !flush { sender?.cancel() }
        outbox?.finish()
        outbox = nil
        if let socket {
            self.socket = nil
            Task {
                if flush { await sender?.value }
                await socket.close(code: 1000)
                for task in readers { task.cancel() }
            }
        } else {
            for task in readers { task.cancel() }
        }
    }

    private func startConnect() {
        generation += 1
        let gen = generation
        setStatus(attempt == 0 ? .connecting : .reconnecting)
        tasks.append(Task { await self.openSocket(gen) })
    }

    private func openSocket(_ gen: Int) async {
        let ticket: FinaticRealtimeTicket
        do {
            ticket = try await getTicket()
        } catch {
            if gen == generation { handleTicketFailure(error) }
            return
        }
        guard gen == generation else { return }
        let base = ticket.url
        let encoded = ticket.ticket.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? ticket.ticket
        guard let url = URL(string: "\(base)\(base.contains("?") ? "&" : "?")ticket=\(encoded)") else {
            return fail(.realtime(code: nil, message: "Realtime ticket URL is invalid", subscriptionId: nil))
        }
        let opened: any FinaticRealtimeSocket
        do {
            opened = try await socketFactory(url)
        } catch {
            if gen == generation { fail(.realtime(code: nil, message: "WebSocket open failed: \(error.localizedDescription)", subscriptionId: nil)) }
            return
        }
        guard gen == generation else {
            await opened.close(code: 1000)
            return
        }
        socket = opened
        let (stream, continuation) = AsyncStream<String>.makeStream()
        outbox = continuation
        messagesPerSecond = Self.defaultMessagesPerSecond
        pumpTask = Task { await self.pump(stream, to: opened) }
        tasks.append(Task { [weak self] in
            var code = 1006
            do {
                while true {
                    let text = try await opened.receive()
                    await self?.handleMessage(text, gen: gen)
                }
            } catch let closed as FinaticRealtimeSocketClosed {
                code = closed.code
            } catch {}
            await self?.handleClose(code, gen: gen)
        })
    }

    /// Sends the queued frames in order, never more than `messagesPerSecond` in any one-second window (plus a
    /// margin): the server drops the excess with `rate_limited`. The history belongs to this socket.
    private func pump(_ stream: AsyncStream<String>, to socket: any FinaticRealtimeSocket) async {
        let clock = ContinuousClock()
        var sentAt: [ContinuousClock.Instant] = []
        let window = Duration.seconds(1) + .milliseconds(Int(Self.pacingMargin * 1000))
        for await text in stream {
            let limit = messagesPerSecond
            while sentAt.count >= limit {
                let oldest = sentAt[sentAt.count - limit]
                let wait = window - (clock.now - oldest)
                if wait <= .zero { break }
                do { try await Task.sleep(for: wait) } catch { return }
            }
            if Task.isCancelled { return }
            sentAt.append(clock.now)
            if sentAt.count > limit * 2 { sentAt.removeFirst(sentAt.count - limit) }
            try? await socket.send(text)
        }
    }

    private func handleTicketFailure(_ error: Error) {
        let failure = FinaticError.from(error)
        if let status = failure.status, Self.fatalTicketStatuses.contains(status) {
            fail(failure)
        } else {
            scheduleReconnect(immediate: false)
        }
    }

    private func handleClose(_ code: Int, gen: Int) {
        guard gen == generation else { return }
        ready = false
        pingTask?.cancel()
        pingTask = nil
        socket = nil
        if code == 4400 || code == 4403 {
            fail(.realtime(code: String(code), message: code == 4403
                ? "No granted account left; run Finatic Connect again"
                : "Realtime connection closed for a malformed message", subscriptionId: nil))
        } else if code == 1000 {
            outbox?.finish()
            outbox = nil
            setStatus(.closed)
        } else {
            // 4401/4410 get a new ticket at once; everything else (including 4429) backs off.
            scheduleReconnect(immediate: (code == 4401 || code == 4410) && attempt == 0)
        }
    }

    private func fail(_ error: FinaticError) {
        teardown()
        attempt = 0
        setStatus(.error, error: error)
    }

    private func scheduleReconnect(immediate: Bool) {
        teardown()
        let ceiling = min(Self.backoffMax, Self.backoffBase * pow(2, Double(min(attempt, 20))))
        let delay = immediate ? 0 : random() * ceiling
        attempt += 1
        setStatus(.reconnecting)
        let gen = generation
        tasks.append(Task {
            if delay > 0 { do { try await self.sleep(delay) } catch { return } }
            await self.reconnect(gen)
        })
    }

    private func reconnect(_ gen: Int) {
        guard gen == generation else { return }
        startConnect()
    }

    // MARK: Frames

    private func handleMessage(_ text: String, gen: Int) {
        guard gen == generation,
              let frame = try? JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8)),
              case let .string(type)? = frame["type"] else { return }
        switch type {
        case "ready": handleReady(frame)
        case "event": handleEvent(frame)
        case "pong": pendingPings = 0
        case "resume_gap": handleResumeGap(frame)
        case "error": handleServerError(frame)
        default: break
        }
    }

    private static func number(_ value: JSONValue?) -> Double? {
        switch value {
        case let .int(n)?: return Double(n)
        case let .decimal(n)?: return NSDecimalNumber(decimal: n).doubleValue
        default: return nil
        }
    }

    /// A stream position: an integer >= 0 (a whole JSON number such as `7.0` counts; a bool, string or fraction does not).
    private static func sequence(_ value: JSONValue?) -> Int? {
        switch value {
        case let .int(n)? where n >= 0: return n
        case let .decimal(n)? where n >= 0 && n < 9_007_199_254_740_992 && Decimal(NSDecimalNumber(decimal: n).intValue) == n: return NSDecimalNumber(decimal: n).intValue
        default: return nil
        }
    }

    private func handleReady(_ frame: [String: JSONValue]) {
        ready = true
        attempt = 0
        messagesPerSecond = Self.defaultMessagesPerSecond
        if case let .dictionary(limits)? = frame["limits"], case let .int(perSecond)? = limits["maxMessagesPerSecond"], perSecond > 0 {
            messagesPerSecond = perSecond
        }
        for id in order { if let active = subscriptions[id] { sendSubscribe(active) } }
        if let last = lastSequence {
            send(["type": "resume", "fromSequence": last])
        } else {
            lastSequence = Self.sequence(frame["latestSequence"]) ?? 0
        }
        let heartbeat = Self.number(frame["heartbeatSeconds"])
        startPing(heartbeat.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } ?? Self.pingInterval)
        setStatus(.open)
    }

    private func handleEvent(_ frame: [String: JSONValue]) {
        // A malformed frame is ignored whole: it must not move the resume position.
        guard let sequence = Self.sequence(frame["sequence"]),
              case let .string(subscriptionId)? = frame["subscriptionId"],
              case let .dictionary(event)? = frame["event"] else { return }
        lastSequence = max(lastSequence ?? 0, sequence)
        guard let active = subscriptions[subscriptionId] else { return }
        let message = FinaticRealtimeMessage(sequence: sequence, subscriptionId: subscriptionId, event: event)
        if let eventId = message.eventId, isDuplicate(subscriptionId, eventId) { return }
        do {
            try active.handler(message)
        } catch {
            emitError(.realtime(code: "handler_error", message: String(describing: error), subscriptionId: subscriptionId))
        }
    }

    /// At-least-once delivery: skip an event already handled for this subscription.
    private func isDuplicate(_ subscriptionId: String, _ eventId: String) -> Bool {
        let key = "\(subscriptionId):\(eventId)"
        if seen.contains(key) { return true }
        seen.insert(key)
        seenOrder.append(key)
        if seenOrder.count > Self.dedupeCapacity { seen.remove(seenOrder.removeFirst()) }
        return false
    }

    private func handleResumeGap(_ frame: [String: JSONValue]) {
        let earliest: Int?
        switch frame["earliestSequence"] {
        case .null?: earliest = nil
        case let value?:
            guard let sequence = Self.sequence(value) else { return }
            earliest = sequence
        case nil: return
        }
        guard let from = Self.sequence(frame["fromSequence"]), let latest = Self.sequence(frame["latestSequence"]) else { return }
        let gap = FinaticRealtimeResumeGap(fromSequence: from, earliestSequence: earliest, latestSequence: latest)
        // The app reloads state now; later resumes start from the live position.
        lastSequence = max(lastSequence ?? 0, gap.latestSequence)
        for listener in gapListeners.values { listener(gap) }
    }

    private func handleServerError(_ frame: [String: JSONValue]) {
        var code = "error"
        if case let .string(value)? = frame["code"] { code = value }
        var message = code
        if case let .string(value)? = frame["message"] { message = value }
        var requestId: String?
        if case let .string(value)? = frame["requestId"] { requestId = value }
        let rejected = requestId.map { subscriptions[$0] != nil } ?? false
        emitError(.realtime(code: code, message: message, subscriptionId: requestId))
        if rejected, code == "invalid_subscription", let requestId {
            // It would be rejected again on every reconnect.
            unsubscribe(requestId)
        }
    }

    // MARK: Sending and heartbeat

    private func sendSubscribe(_ active: Active) {
        var message: [String: Any] = ["type": "subscribe", "requestId": active.id, "subscriptionId": active.id]
        if let events = active.events { message["eventTypes"] = events }
        if let accounts = active.accounts { message["accountIds"] = accounts }
        send(message)
    }

    private func send(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message, options: [.sortedKeys]) else { return }
        outbox?.yield(String(decoding: data, as: UTF8.self))
    }

    private func startPing(_ interval: TimeInterval) {
        pingTask?.cancel()
        pendingPings = 0
        let gen = generation
        pingTask = Task {
            while !Task.isCancelled {
                do { try await self.sleep(interval) } catch { return }
                await self.pingTick(gen)
            }
        }
    }

    private func pingTick(_ gen: Int) {
        guard gen == generation else { return }
        if pendingPings >= Self.maxMissedPongs {
            scheduleReconnect(immediate: false)
            return
        }
        pendingPings += 1
        send(["type": "ping"])
    }
}

extension Finatic {
    /// The realtime client (beta): needs a started session, because the ticket route is
    /// session-scoped. One shared socket per `Finatic`; it opens on the first `subscribe`.
    ///
    /// ```swift
    /// let realtime = try finatic.realtime()
    /// let sub = await realtime.subscribe(events: ["order.filled"]) { message in print(message.event) }
    /// ```
    public func realtime(socketFactory: FinaticRealtimeSocketFactory? = nil) throws -> FinaticRealtimeClient {
        guard state.sessionId != nil else { throw FinaticError.sessionNotStarted }
        return lock.locked {
            if let existing = _realtime { return existing }
            let config = configuration
            let client = FinaticRealtimeClient(getTicket: { try await Finatic.fetchTicket(config) }, socketFactory: socketFactory)
            _realtime = client
            return client
        }
    }

    static func fetchTicket(_ config: FinaticAPIConfiguration) async throws -> FinaticRealtimeTicket {
        let envelope: RealtimeTicketResponseEnvelope
        do {
            envelope = try await RealtimeAPI.createRealtimeTicket(apiConfiguration: config)
        } catch {
            throw FinaticError.from(error)
        }
        try FinaticError.throwIfFailed(envelope.error, traceId: envelope.traceId)
        guard let data = envelope.success?.data else { throw FinaticError.invalidResponse("realtime ticket response has no data") }
        return FinaticRealtimeTicket(ticket: data.ticket, url: data.url)
    }
}
