#if os(macOS) || os(Linux)  // needs Process; iOS simulator builds skip it (macOS job covers URLSession)
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import FinaticClient

// The realtime client against the shared protocol simulator (a real WebSocket server on localhost).
//
// Scenarios live in conformance/realtime-sim.json and the simulator in conformance/realtime_sim.py; both are
// byte-identical copies from FinaticORG/.github `sdk-conformance/` (spec: realtime-protocol.md). A failure here
// is a behaviour difference from the other SDKs' realtime clients: fix the client, never loosen the scenario.
//
// The client under test is the real one with its default socket (`URLSessionWebSocketTask`). The simulator needs
// `python3` on PATH; a missing interpreter fails the run (it is never skipped silently).

private let scenarioWaitSeconds: TimeInterval = 8

/// Known platform limit (macOS/iOS): `URLSessionWebSocketTask` never puts a WebSocket close frame on the wire.
/// Evidence (CI, GitHub macOS runner): the simulator logged only text frames (0x81) and then EOF, for every way of
/// closing the task (`cancel(with: .normalClosure)` at once, after a delay, after a ping, with and without a running
/// `receive()`); `task.closeCode` is 1000 locally. So the server sees 1006 where Linux/other SDKs show 1000.
/// On Apple platforms the only tolerated simulator violations are therefore "client closed with 1006, wanted 1000".
private func onlyAppleCloseFrameViolations(_ report: [String: Any]) -> Bool {
    #if canImport(FoundationNetworking)
    return false
    #else
    let violations = (report["violations"] as? [String]) ?? []
    return !violations.isEmpty && violations.allSatisfy { $0.contains("client closed with 1006, wanted 1000") }
    #endif
}

private struct SimFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// Spawns `realtime_sim.py --exit-on-stdin-close` and reads `{"port":N}`; closing stdin stops it.
private final class Simulator: @unchecked Sendable {
    let port: Int
    private let process = Process()
    private let stdin = Pipe()

    init() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("conformance")
        let stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", dir.appendingPathComponent("realtime_sim.py").path, "--exit-on-stdin-close"]
        process.standardInput = stdin
        process.standardOutput = stdout
        try process.run()
        var buffer = Data()
        while !buffer.contains(UInt8(ascii: "\n")) {
            let chunk = stdout.fileHandleForReading.availableData
            if chunk.isEmpty { throw SimFailure("simulator exited before printing its port (is python3 installed?)") }
            buffer.append(chunk)
        }
        let line = buffer.prefix { $0 != UInt8(ascii: "\n") }
        guard let json = try JSONSerialization.jsonObject(with: Data(line)) as? [String: Any], let port = json["port"] as? Int else {
            throw SimFailure("unexpected simulator output: \(String(decoding: line, as: UTF8.self))")
        }
        self.port = port
    }

    func stop() {
        try? stdin.fileHandleForWriting.close()
        process.terminate()
        process.waitUntilExit()
    }

    func request(_ path: String, method: String = "GET") async throws -> (Int, Data) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        request.httpMethod = method
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    func report(_ id: String) async throws -> [String: Any] {
        let (_, data) = try await request("/scenarios/\(id)/report")
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}

private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var _delivered: [String] = []
    private var _statuses: [String] = []
    private var _errors: [FinaticError] = []
    private var _gaps: [FinaticRealtimeResumeGap] = []
    var delivered: [String] { lock.locked { _delivered } }
    var statuses: [String] { lock.locked { _statuses } }
    var errors: [FinaticError] { lock.locked { _errors } }
    var gaps: [FinaticRealtimeResumeGap] { lock.locked { _gaps } }
    func deliver(_ value: String) { lock.locked { _delivered.append(value) } }
    func status(_ value: String) { lock.locked { _statuses.append(value) } }
    func error(_ value: FinaticError) { lock.locked { _errors.append(value) } }
    func gap(_ value: FinaticRealtimeResumeGap) { lock.locked { _gaps.append(value) } }
}

final class RealtimeSimulatorTests: XCTestCase {
    /// Started on first use, stopped in `tearDown`.
    private static let started: Result<Simulator, SimFailure> = {
        do { return .success(try Simulator()) } catch { return .failure(SimFailure("\(error)")) }
    }()
    private static var simulator: Simulator? { if case let .success(sim) = started { return sim } else { return nil } }
    private static var startupError: String? { if case let .failure(error) = started { return error.description } else { return nil } }

    override class func tearDown() { simulator?.stop() }

    func testScenariosAreLoaded() throws {
        XCTAssertNil(Self.startupError)
        XCTAssertEqual(try Self.scenarios().count, 30)
    }

    func testEveryScenario() async throws {
        let sim = try XCTUnwrap(Self.simulator, Self.startupError ?? "simulator not started")
        var failures: [String] = []
        for scenario in try Self.scenarios() {
            let id = scenario["id"] as! String
            do {
                try await Self.run(scenario, sim)
            } catch {
                failures.append("\(id): \(error)")
            }
        }
        XCTAssertTrue(failures.isEmpty, "\(failures.count) scenario(s) failed:\n" + failures.joined(separator: "\n"))
    }

    // MARK: Harness

    /// Linux cannot open `URLSessionWebSocketTask` (see RawWebSocket.swift); Apple platforms use the SDK default.
    private static var linuxSocketFactory: FinaticRealtimeSocketFactory? {
        #if canImport(FoundationNetworking)
        return { url in try RawWebSocket(url: url) }
        #else
        return nil
        #endif
    }

    private static func scenarios() throws -> [[String: Any]] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("conformance/realtime-sim.json")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        return json["scenarios"] as! [[String: Any]]
    }

    private static func run(_ scenario: [String: Any], _ sim: Simulator) async throws {
        let id = scenario["id"] as! String
        let steps = (scenario["client"] as! [String: Any])["steps"] as! [[String: Any]]
        let expected = scenario["expect"] as! [String: Any]
        let collected = Collected()
        let socketFactory: FinaticRealtimeSocketFactory? = Self.linuxSocketFactory
        let client = FinaticRealtimeClient(getTicket: {
            let (status, data) = try await sim.request("/scenarios/\(id)/ticket", method: "POST")
            guard status == 200 else { throw FinaticError.api(statusCode: status, code: nil, message: "ticket request failed (\(status))", traceId: nil) }
            let body = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            return FinaticRealtimeTicket(ticket: body["ticket"] as! String, url: body["url"] as! String)
        }, socketFactory: socketFactory)
        _ = await client.onStatusChange { status, _ in collected.status(status.rawValue) }
        _ = await client.onError { collected.error($0) }
        _ = await client.onResumeGap { collected.gap($0) }
        var subscriptions: [String: FinaticRealtimeSubscription] = [:]

        func until(_ what: String, _ condition: () async throws -> Bool) async throws {
            let deadline = Date().addingTimeInterval(scenarioWaitSeconds)
            while try await !condition() {
                if Date() > deadline {
                    let report = (try? await sim.report(id)) ?? [:]
                    throw SimFailure("timed out waiting for \(what) (statuses \(collected.statuses), delivered \(collected.delivered.count), simulator \(report))")
                }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }

        var result: Result<Void, Error> = .success(())
        do {
            for step in steps {
                let (kind, arg) = step.first!
                switch kind {
                case "subscribe":
                    let options = arg as! [String: Any]
                    for _ in 0..<(options["count"] as? Int ?? 1) {
                        let sub = await client.subscribe(events: options["events"] as? [String], accounts: options["accounts"] as? [String]) { message in
                            collected.deliver("\(message.subscriptionId):\(message.eventId ?? "")")
                        }
                        subscriptions[sub.id] = sub
                    }
                case "unsubscribe":
                    subscriptions[arg as! String]!.unsubscribe()
                case "sleep_ms":
                    try await Task.sleep(nanoseconds: UInt64(arg as! Int) * 1_000_000)
                case "await":
                    let (what, value) = (arg as! [String: Any]).first!
                    switch what {
                    case "status": try await until("status=\(value)") { await client.status.rawValue == value as! String }
                    case "delivered": try await until("delivered=\(value)") { collected.delivered.count >= value as! Int }
                    case "gaps": try await until("gaps=\(value)") { collected.gaps.count >= value as! Int }
                    case "errors": try await until("errors=\(value)") { collected.errors.count >= value as! Int }
                    case "sockets_opened": try await until("sockets_opened=\(value)") { (try await sim.report(id)["sockets_opened"] as? Int ?? 0) >= value as! Int }
                    case "sim_done":
                        try await until("sim_done") {
                            let report = try await sim.report(id)
                            return report["done"] as? Bool == true || onlyAppleCloseFrameViolations(report)
                        }
                    default: throw SimFailure("unknown await \(what)")
                    }
                default:
                    throw SimFailure("unknown client step \(kind)")
                }
            }
            try await Task.sleep(nanoseconds: 50_000_000)
            try await check(expected, id: id, sim: sim, client: client, collected: collected)
        } catch {
            result = .failure(error)
        }
        await client.close()
        try result.get()
    }

    private static func check(_ expected: [String: Any], id: String, sim: Simulator, client: FinaticRealtimeClient,
                              collected: Collected) async throws {
        func require(_ ok: Bool, _ message: @autoclosure () -> String) throws { if !ok { throw SimFailure(message()) } }
        let report = try await sim.report(id)
        let appleCloseOnly = onlyAppleCloseFrameViolations(report)
        let violations = report["violations"] as? [Any] ?? []
        try require(violations.isEmpty || appleCloseOnly, "simulator violations: \(violations)")
        try require(report["done"] as? Bool == true || appleCloseOnly, "simulator script not finished: \(report)")
        if let want = expected["delivered"] as? [String] { try require(collected.delivered == want, "delivered \(collected.delivered) != \(want)") }
        if let want = expected["delivered_count"] as? Int { try require(collected.delivered.count == want, "delivered count \(collected.delivered.count) != \(want)") }
        if let want = expected["delivered_last"] as? [String] {
            try require(Array(collected.delivered.suffix(want.count)) == want, "delivered tail \(collected.delivered.suffix(want.count)) != \(want)")
        }
        if let want = expected["final_status"] as? String {
            let got = await client.status.rawValue
            try require(got == want, "final status \(got) != \(want)")
        }
        if let want = expected["error"] as? [String: Any], let code = want["code"] {
            let error = await client.lastError
            let wanted = "\(code)"
            try require(error?.code == wanted || error?.status.map(String.init) == wanted, "error \(String(describing: error)) does not carry code \(wanted)")
        }
        if let want = expected["errors"] as? [[String: Any]] {
            let got = collected.errors.map { error -> [String: String] in
                var entry = ["code": error.code ?? ""]
                if case let .realtime(_, _, subscriptionId) = error, let subscriptionId { entry["subscriptionId"] = subscriptionId }
                return entry
            }
            let wanted = want.map { $0.mapValues { "\($0)" } }
            try require(got == wanted, "errors \(got) != \(wanted)")
        }
        if let want = expected["gaps"] as? [[String: Any]] {
            let got = collected.gaps.map { gap -> [String: Any] in
                ["action": "refresh_via_rest", "fromSequence": gap.fromSequence,
                 "earliestSequence": gap.earliestSequence as Any? ?? NSNull(), "latestSequence": gap.latestSequence]
            }
            try require(NSArray(array: got).isEqual(to: want), "gaps \(got) != \(want)")
        }
        if let want = expected["statuses_in_order"] as? [String] {
            var index = 0
            for status in collected.statuses where index < want.count && status == want[index] { index += 1 }
            try require(index == want.count, "statuses \(collected.statuses) do not contain \(want) in order")
        }
        let ceilings = expected["max_reconnect_delay_ms"] as? [Any] ?? []
        let delays = (report["reconnect_delays_ms"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.doubleValue }
        for (i, ceiling) in ceilings.enumerated() {
            if let ceiling = (ceiling as? NSNumber)?.doubleValue, i < delays.count { try require(delays[i] <= ceiling, "reconnect delay \(i) \(delays[i]) ms > \(ceiling) ms") }
        }
        for (key, value) in expected["sim"] as? [String: Any] ?? [:] {
            try require((report[key] as? NSObject) == (value as? NSObject), "sim \(key) = \(String(describing: report[key])), want \(value)")
        }
    }
}
#endif
