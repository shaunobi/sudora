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

    public func check(recipients: [String], own: String) throws {
        switch self {
        case .reading: throw Refusal(errorDescription: "This version only reads mail. Sending is turned off.")
        case .testing:
            guard recipients.allSatisfy({ $0.lowercased() == own.lowercased() }) else {
                throw Refusal(errorDescription: "This test version sends only to your own address.")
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
