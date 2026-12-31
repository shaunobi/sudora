import XCTest
@testable import SudoraCore

final class ShortcutTests: XCTestCase {
    private func check<A: KeyedAction>(_ actions: A.Type) {
        let keys = A.keys.values.flatMap(\.self)
        XCTAssertEqual(keys.count, Set(keys).count, "\(A.self) uses a key twice.")
        XCTAssertEqual(A.allCases.count, Set(A.allCases.map(\.title)).count)
        for key in keys {
            XCTAssertNotNil(key.wholeMatch(of: /⌃?⌥?⇧?⌘?([^a-z⌃⌥⇧⌘]|Space|Page Up|Page Down|Home|End|Tab|Esc)/), key)
            XCTAssertTrue(A.matching(key).map { A.keys[$0]!.contains(key) } == true)
        }
    }

    func testEveryKeyHasOneMeaningInItsPlace() {
        check(ScreenAction.self)
        check(MailAction.self)
        check(WritingAction.self)
        check(CalendarAction.self)
        check(EventAction.self)
        XCTAssertEqual(MailAction.matching("↓"), .down)
        XCTAssertNil(MailAction.matching("⌃J"))
    }
}
