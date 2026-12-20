import Foundation
import XCTest

// Diagnostic (Apple platforms only): which way of closing a URLSessionWebSocketTask makes the simulator see
// close code 1000 instead of 1006. Prints one line per variant ("PROBE ...") and asserts nothing.
#if !os(Linux)
final class URLSessionCloseProbeTests: XCTestCase {
    private func startSim() throws -> (Process, Pipe, Int) {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("conformance")
        let process = Process(), stdin = Pipe(), stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", dir.appendingPathComponent("realtime_sim.py").path, "--exit-on-stdin-close"]
        process.standardInput = stdin
        process.standardOutput = stdout
        try process.run()
        var buffer = Data()
        while !buffer.contains(UInt8(ascii: "\n")) { buffer.append(stdout.fileHandleForReading.availableData) }
        let json = try JSONSerialization.jsonObject(with: Data(buffer.prefix { $0 != UInt8(ascii: "\n") })) as! [String: Any]
        return (process, stdin, json["port"] as! Int)
    }

    private func json(_ port: Int, _ path: String, post: Bool = false) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        if post { request.httpMethod = "POST" }
        let (data, _) = try await URLSession.shared.data(for: request)
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    private func variant(_ name: String, _ body: @escaping (URLSessionWebSocketTask, URLSession) async throws -> Void) async throws {
        let (process, stdin, port) = try startSim()
        defer { try? stdin.fileHandleForWriting.close(); process.terminate(); process.waitUntilExit() }
        let id = "subscribe-filters"
        let ticket = try await json(port, "/scenarios/\(id)/ticket", post: true)
        let url = URL(string: "\(ticket["url"] as! String)?ticket=\(ticket["ticket"] as! String)")!
        let session = URLSession(configuration: .ephemeral)
        let task = session.webSocketTask(with: url)
        task.resume()
        _ = try await task.receive() // ready
        let frame = #"{"type":"subscribe","requestId":"s1","subscriptionId":"s1","eventTypes":["order.filled","account.updated"],"accountIds":["acct_1"]}"#
        try await task.send(.string(frame))
        try await body(task, session)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let report = try await json(port, "/scenarios/\(id)/report")
        print("PROBE \(name): client_close_codes=\(report["client_close_codes"] ?? "?") violations=\(report["violations"] ?? "?") taskState=\(task.state.rawValue) closeCode=\(task.closeCode.rawValue)")
        withExtendedLifetime(session) {}
    }

    func testProbeCloseVariants() async throws {
        try await variant("A cancel(with:) at once") { task, _ in task.cancel(with: .normalClosure, reason: nil) }
        try await variant("B cancel(with:) after 300ms") { task, _ in
            try await Task.sleep(nanoseconds: 300_000_000)
            task.cancel(with: .normalClosure, reason: nil)
        }
        try await variant("C ping then cancel(with:)") { task, _ in
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in task.sendPing { _ in c.resume() } }
            task.cancel(with: .normalClosure, reason: nil)
        }
        try await variant("D receive loop running, cancel(with:) from outside") { task, _ in
            let reader = Task { while true { _ = try await task.receive() } }
            try await Task.sleep(nanoseconds: 200_000_000)
            task.cancel(with: .normalClosure, reason: nil)
            reader.cancel()
        }
        try await variant("E receive loop running, Task cancelled first then cancel(with:)") { task, _ in
            let reader = Task { while true { _ = try await task.receive() } }
            try await Task.sleep(nanoseconds: 200_000_000)
            reader.cancel()
            task.cancel(with: .normalClosure, reason: nil)
        }
        try await variant("F custom code 1000 via cancel(with: 1000 raw)") { task, _ in
            task.cancel(with: URLSessionWebSocketTask.CloseCode(rawValue: 1000)!, reason: Data())
        }
    }
}
#endif
