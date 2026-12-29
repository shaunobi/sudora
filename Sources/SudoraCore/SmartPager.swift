import CoreGraphics

public enum SmartPager {
    public static let peek: CGFloat = 69

    public static func amount(_ height: CGFloat) -> CGFloat { height * 2 / 3 }

    public static func destination(
        direction: Inbox.Direction, viewport: CGRect, message: CGRect
    ) -> CGFloat? {
        guard viewport.height > 0, message.height > 0 else { return viewport.minY }
        let amount = amount(viewport.height)
        let tolerance: CGFloat = 1
        switch direction {
        case .backward:
            guard viewport.maxY + tolerance < message.maxY else { return nil }
            return min(viewport.minY + amount, message.maxY - viewport.height)
        case .forward:
            guard viewport.minY - tolerance > message.minY else { return nil }
            return max(viewport.minY - amount, message.minY)
        }
    }
}
