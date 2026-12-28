#if CHANGES
import Foundation

enum SMTPClient {
    private static func reply(_ wire: Wire) async throws -> (code: Int, lines: [String]) {
        var lines: [String] = []
        while true {
            let line = String(decoding: try await wire.line(), as: UTF8.self)
            guard line.count >= 3, let code = Int(line.prefix(3)) else { throw MailError.unexpected("This may not be a sending server.") }
            lines.append(String(line.dropFirst(4)))
            if line.dropFirst(3).first != "-" { return (code, lines) }
        }
    }

    @discardableResult
    private static func expect(_ code: Int, _ wire: Wire, _ command: String? = nil) async throws -> [String] {
        if let command { try await wire.send(command) }
        let answer = try await reply(wire)
        guard answer.code / 100 == code / 100 else { throw MailError.refused(answer.lines.joined(separator: " ")) }
        return answer.lines
    }

    private static func connect(_ server: Server, user: String, password: String) async throws -> Wire {
        let wire = try Wire(server)
        do {
            try await expect(220, wire)
            var features = try await expect(250, wire, "EHLO [127.0.0.1]")
            if server.security == .startTLS {
                guard features.contains(where: { $0.uppercased() == "STARTTLS" }) else { throw MailError.insecure }
                try await expect(220, wire, "STARTTLS")
                try await wire.startTLS()
                features = try await expect(250, wire, "EHLO [127.0.0.1]")
            }
            guard await wire.secure || server.isLocal else { throw MailError.insecure }
            let methods = features.first { $0.uppercased().hasPrefix("AUTH") }?.uppercased() ?? ""
            do {
                if methods.contains("PLAIN") || !methods.contains("LOGIN") {
                    try await expect(235, wire, "AUTH PLAIN " + Data("\0\(user)\0\(password)".utf8).base64EncodedString())
                } else {
                    try await expect(334, wire, "AUTH LOGIN")
                    try await expect(334, wire, Data(user.utf8).base64EncodedString())
                    try await expect(235, wire, Data(password.utf8).base64EncodedString())
                }
            } catch MailError.refused(let text) {
                throw MailError.signIn(text)
            }
            return wire
        } catch {
            await wire.close()
            throw error
        }
    }

    static func check(_ server: Server, user: String, password: String) async throws {
        let wire = try await connect(server, user: user, password: password)
        try? await wire.send("QUIT")
        await wire.close()
    }

    static func send(_ message: Outgoing.Message, own: String, testAddresses: [String] = [], server: Server, user: String,
                     password: String) async throws {
        try Stage.current.check(recipients: message.recipients, own: own, alsoAllowed: testAddresses)
        let wire = try await connect(server, user: user, password: password)
        do {
            try await expect(250, wire, "MAIL FROM:<\(message.sender)>")
            for recipient in message.recipients { try await expect(250, wire, "RCPT TO:<\(recipient)>") }
            let ready = try await { try await wire.send("DATA"); return try await reply(wire) }()
            guard ready.code == 354 else { throw MailError.refused(ready.lines.joined(separator: " ")) }
        } catch {
            await wire.close()
            throw error
        }
        do {
            try await wire.send(stuffed(message.data) + Data(".\r\n".utf8))
            try await expect(250, wire)
        } catch let error as MailError {
            await wire.close()
            if case .refused = error { throw error }
            throw MailError.uncertain
        } catch {
            await wire.close()
            throw MailError.uncertain
        }
        try? await wire.send("QUIT")
        await wire.close()
    }

    static func stuffed(_ data: Data) -> Data {
        var result = Data(capacity: data.count + 64)
        var lineStart = true
        for b in data {
            if lineStart && b == 46 { result.append(46) }
            result.append(b)
            lineStart = b == 10
        }
        if !lineStart { result += Data("\r\n".utf8) }
        return result
    }
}
#endif
