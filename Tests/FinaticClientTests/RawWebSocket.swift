#if canImport(FoundationNetworking)
import Foundation
import Glibc
@testable import FinaticClient

// Test-only WebSocket client (RFC 6455, text frames) over a plain TCP socket, for Linux.
//
// swift-corelibs-foundation (Swift 6.0) ships `URLSessionWebSocketTask` but cannot open a connection: every task
// fails with NSURLErrorUnsupportedURL (-1002), so the SDK's default socket does not work on Linux. The simulator
// tests therefore inject this socket through `FinaticRealtimeSocketFactory` there. Apple platforms use the SDK's
// default `URLSessionWebSocketTask` socket instead. Only `ws://` is supported (the simulator is on localhost).

struct RawWebSocketError: Error, CustomStringConvertible {
    let description: String
}

final class RawWebSocket: FinaticRealtimeSocket, @unchecked Sendable {
    private enum Item { case text(String), closed(Int) }

    private let fd: Int32
    private let lock = NSLock()
    private var closing = false
    private let stream: AsyncStream<Item>
    private let continuation: AsyncStream<Item>.Continuation

    init(url: URL) throws {
        guard url.scheme == "ws", let host = url.host else { throw RawWebSocketError(description: "only ws:// URLs: \(url)") }
        let port = url.port ?? 80
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        var found: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &found) == 0, let info = found else {
            throw RawWebSocketError(description: "cannot resolve \(host)")
        }
        defer { freeaddrinfo(found) }
        let descriptor = socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
        guard descriptor >= 0, connect(descriptor, info.pointee.ai_addr, info.pointee.ai_addrlen) == 0 else {
            if descriptor >= 0 { Glibc.close(descriptor) }
            throw RawWebSocketError(description: "cannot connect to \(host):\(port)")
        }
        fd = descriptor
        (stream, continuation) = AsyncStream<Item>.makeStream()

        var target = url.path.isEmpty ? "/" : url.path
        if let query = url.query { target += "?\(query)" }
        let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
        let request = "GET \(target) HTTP/1.1\r\nHost: \(host):\(port)\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            + "Sec-WebSocket-Key: \(key)\r\nSec-WebSocket-Version: 13\r\n\r\n"
        try writeAll(Array(request.utf8))
        var head = [UInt8]()
        while !head.suffix(4).elementsEqual([13, 10, 13, 10]) {
            guard let byte = try? readExactly(1) else {
                Glibc.close(descriptor)
                throw RawWebSocketError(description: "handshake: connection closed")
            }
            head.append(byte[0])
            if head.count > 16384 { Glibc.close(descriptor); throw RawWebSocketError(description: "handshake: header too large") }
        }
        guard String(decoding: head, as: UTF8.self).hasPrefix("HTTP/1.1 101") else {
            Glibc.close(descriptor)
            throw RawWebSocketError(description: "handshake rejected: \(String(decoding: head.prefix(40), as: UTF8.self))")
        }
        Thread.detachNewThread { [self] in readLoop() }
    }

    func send(_ text: String) async throws { try writeFrame(opcode: 0x1, payload: Array(text.utf8)) }

    func receive() async throws -> String {
        for await item in stream {
            switch item {
            case let .text(text): return text
            case let .closed(code): throw FinaticRealtimeSocketClosed(code: code)
            }
        }
        throw FinaticRealtimeSocketClosed(code: 1006)
    }

    func close(code: Int) async {
        let already = lock.locked { () -> Bool in
            if closing { return true }
            closing = true
            try? writeFrameLocked(opcode: 0x8, payload: [UInt8(code >> 8), UInt8(code & 0xFF)])
            return false
        }
        if already { return }
        // Let the simulator read the close frame before the TCP connection ends.
        usleep(20_000)
        shutdown(fd, Int32(SHUT_RDWR))
    }

    // MARK: Frames

    private func readLoop() {
        var code = 1006
        loop: while true {
            guard let header = try? readExactly(2) else { break }
            let opcode = header[0] & 0x0F
            var length = Int(header[1] & 0x7F)
            if length == 126, let more = try? readExactly(2) { length = Int(more[0]) << 8 | Int(more[1]) }
            else if length == 126 { break }
            if length == 127 {
                guard let more = try? readExactly(8) else { break }
                length = more.reduce(0) { $0 << 8 | Int($1) }
            }
            guard let payload = try? readExactly(length) else { break }
            switch opcode {
            case 0x1, 0x0: continuation.yield(.text(String(decoding: payload, as: UTF8.self)))
            case 0x8:
                code = payload.count >= 2 ? Int(payload[0]) << 8 | Int(payload[1]) : 1005
                break loop
            case 0x9: try? writeFrame(opcode: 0xA, payload: payload)
            default: break
            }
        }
        continuation.yield(.closed(code))
        continuation.finish()
        shutdown(fd, Int32(SHUT_RDWR))
        Glibc.close(fd)
    }

    private func readExactly(_ count: Int) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress! + offset, count - offset) }
            if n <= 0 { throw RawWebSocketError(description: "connection closed") }
            offset += n
        }
        return buffer
    }

    private func writeAll(_ bytes: [UInt8]) throws {
        var offset = 0
        while offset < bytes.count {
            let n = bytes.withUnsafeBytes { write(fd, $0.baseAddress! + offset, bytes.count - offset) }
            if n <= 0 { throw RawWebSocketError(description: "write failed") }
            offset += n
        }
    }

    private func writeFrame(opcode: UInt8, payload: [UInt8]) throws {
        try lock.locked { try writeFrameLocked(opcode: opcode, payload: payload) }
    }

    /// Client frames are masked (RFC 6455 section 5.3). The caller holds `lock`.
    private func writeFrameLocked(opcode: UInt8, payload: [UInt8]) throws {
        var frame: [UInt8] = [0x80 | opcode]
        if payload.count < 126 {
            frame.append(UInt8(0x80) | UInt8(payload.count))
        } else if payload.count < 65536 {
            frame += [UInt8(0x80 | 126), UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)]
        } else {
            frame.append(UInt8(0x80 | 127))
            for shift in stride(from: 56, through: 0, by: -8) { frame.append(UInt8((payload.count >> shift) & 0xFF)) }
        }
        let mask = (0..<4).map { _ in UInt8.random(in: 0...255) }
        frame += mask
        for (i, byte) in payload.enumerated() { frame.append(byte ^ mask[i % 4]) }
        try writeAll(frame)
    }
}
#endif
