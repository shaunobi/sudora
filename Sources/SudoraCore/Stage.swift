import Foundation

public enum Stage: String, Sendable {
    case reading, testing, full

    #if ANYONE
    public static let current = Stage.full
    #elseif CHANGES
    public static let current = Stage.testing
    #else
    public static let current = Stage.reading
    #endif

    public struct Refusal: LocalizedError, Equatable {
        public let errorDescription: String?
    }

    public static func testAddresses(in directory: URL) -> [String] {
        let text = (try? String(contentsOf: directory.appendingPathComponent("test-addresses.txt"), encoding: .utf8)) ?? ""
        return text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { Address(email: $0).isValid }
    }

    public func check(recipients: [String], own: String, alsoAllowed: [String] = []) throws {
        switch self {
        case .reading: throw Refusal(errorDescription: "This version only reads mail. Sending is turned off.")
        case .testing:
            let allowed = [own] + alsoAllowed
            guard recipients.allSatisfy({ recipient in allowed.contains { $0.lowercased() == recipient.lowercased() } }) else {
                throw Refusal(errorDescription: "This test version sends only to \(allowed.formatted(.list(type: .and))).")
            }
        case .full: break
        }
    }

    public func refusal(for change: QueuedChange, own: String) -> String? {
        switch self {
        case .reading: "This version only reads mail."
        case .testing where change.move != nil && change.address.lowercased() != own.lowercased():
            "This test version archives and deletes only mail you sent yourself."
        default: nil
        }
    }
}
