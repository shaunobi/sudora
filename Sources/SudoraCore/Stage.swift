import Foundation

public enum Stage: Sendable {
    case reading, full

    #if CHANGES
    public static let current = Stage.full
    #else
    public static let current = Stage.reading
    #endif

    public struct Refusal: LocalizedError, Equatable {
        public let errorDescription: String?
    }
}
