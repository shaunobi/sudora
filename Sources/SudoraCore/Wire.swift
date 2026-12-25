import Foundation

public enum Security: String, Codable, CaseIterable, Sendable {
    case tls, startTLS, none
}

public struct Server: Codable, Equatable, Sendable {
    public var host: String
    public var port: Int
    public var security: Security

    public init(host: String, port: Int, security: Security) {
        self.host = host
        self.port = port
        self.security = security
    }

    public var isLocal: Bool { ["localhost", "127.0.0.1", "::1"].contains(host) }
}

public enum MailError: LocalizedError, Equatable {
    case insecure, closed, refused(String), signIn(String), unexpected(String), missing(String), untrusted, unreachable, uncertain

    public var errorDescription: String? {
        switch self {
        case .insecure: "The mail server doesn’t offer a secure connection, so Sudora won’t sign in."
        case .closed: "The server closed the connection."
        case .refused(let text): "The server said: \(text)"
        case .signIn(let text): "The server didn’t accept the sign-in. \(text)"
        case .unexpected(let text): "The server sent something Sudora can’t read. \(text)"
        case .missing(let text): text
        case .untrusted: "A secure connection couldn’t be made. The server’s certificate may be expired, or may not match its address."
        case .unreachable: "The server can’t be reached. Check the internet connection and the server address and port."
        case .uncertain: "The connection dropped while sending, so the message may have been sent. Check your Sent folder and with the recipient before sending it again."
        }
    }
}

actor Wire {
    private let task: URLSessionStreamTask
    private let session: URLSession
    private var buffer = Data()
    private var ended = false
    private(set) var secure = false

    init(_ server: Server) throws {
        guard server.security != .none || server.isLocal else { throw MailError.insecure }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        configuration.timeoutIntervalForRequest = 60
        session = URLSession(configuration: configuration)
        task = session.streamTask(withHostName: server.host, port: server.port)
        if server.security == .tls {
            task.startSecureConnection()
            secure = true
        }
        task.resume()
    }

    deinit { session.invalidateAndCancel() }

    func startTLS() throws {
        guard buffer.isEmpty else { throw MailError.insecure }
        task.startSecureConnection()
        secure = true
    }

    private func plainly<T: Sendable>(_ work: () async throws -> T) async throws -> T {
        do { return try await work() } catch {
            let error = error as NSError
            if error.domain == NSOSStatusErrorDomain, -9999 ... -9800 ~= error.code { throw MailError.untrusted }
            if error.domain == NSPOSIXErrorDomain { throw MailError.unreachable }
            throw error
        }
    }

    private func fill() async throws {
        guard !ended else { throw MailError.closed }
        let (data, atEOF) = try await plainly { try await task.readData(ofMinLength: 1, maxLength: 1 << 18, timeout: 60) }
        if let data { buffer.append(data) }
        ended = atEOF
        if data?.isEmpty != false && atEOF { throw MailError.closed }
    }

    func line() async throws -> Data {
        var searched = 0
        while true {
            let start = buffer.startIndex
            if let end = buffer[(start + searched)...].firstIndex(of: 10) {
                var line = Data(buffer[start..<end])
                buffer = Data(buffer[(end + 1)...])
                if line.last == 13 { line.removeLast() }
                return line
            }
            searched = buffer.count
            guard searched < 1 << 24 else { throw MailError.unexpected("The reply is too long.") }
            try await fill()
        }
    }

    func bytes(_ count: Int) async throws -> Data {
        guard 0..<(1 << 28) ~= count else { throw MailError.unexpected("The reply is too long.") }
        while buffer.count < count { try await fill() }
        let split = buffer.startIndex + count
        let result = Data(buffer[..<split])
        buffer = Data(buffer[split...])
        return result
    }

    func send(_ data: Data) async throws {
        try await plainly { try await task.write(data, timeout: 60) }
    }

    func send(_ line: String) async throws {
        try await send(Data((line + "\r\n").utf8))
    }

    func close() {
        task.cancel()
        session.invalidateAndCancel()
        ended = true
    }
}
