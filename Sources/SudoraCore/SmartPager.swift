import CoreGraphics

public enum SmartPager {
    public static func destination(
        direction: Inbox.Direction, viewport: CGRect, message: CGRect
    ) -> CGFloat? {
        guard viewport.height > 0, message.height > 0 else { return viewport.minY }
        let amount = viewport.height * 2 / 3
        let tolerance: CGFloat = 1
        switch direction {
        case .forward:
            guard viewport.maxY + tolerance < message.maxY else { return nil }
            return min(viewport.minY + amount, message.maxY - viewport.height)
        case .backward:
            guard viewport.minY - tolerance > message.minY else { return nil }
            return max(viewport.minY - amount, message.minY)
        }
    }
}
