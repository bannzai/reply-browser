import XCTest
@testable import ReplyBrowser

/// ページを受け取った時に、owner が今のページを読んでいる最中とみなすかの判定を確かめる。
final class OwnerIsReadingTests: XCTestCase {
    /// ページを受け取った時刻。
    private let now = Date(timeIntervalSince1970: 1_000_000)

    func testAnAppThatIsNotInFrontIsNotBeingRead() {
        XCTAssertFalse(AppDelegate.ownerIsReading(activeSince: nil, windowRestoredAt: nil, pageWindowIsShown: true, now: now))
    }

    func testAnAppInFrontForOneSecondIsBeingRead() {
        XCTAssertTrue(AppDelegate.ownerIsReading(activeSince: now.addingTimeInterval(-1), windowRestoredAt: nil, pageWindowIsShown: true, now: now))
    }

    func testAnAppInFrontForALongTimeIsBeingRead() {
        XCTAssertTrue(AppDelegate.ownerIsReading(activeSince: now.addingTimeInterval(-3600), windowRestoredAt: nil, pageWindowIsShown: true, now: now))
    }

    func testAnAppThatCameToFrontLessThanOneSecondAgoIsNotBeingRead() {
        XCTAssertFalse(AppDelegate.ownerIsReading(activeSince: now.addingTimeInterval(-0.999), windowRestoredAt: nil, pageWindowIsShown: true, now: now))
    }

    func testAnAppThatCameToFrontAtTheSameMomentIsNotBeingRead() {
        XCTAssertFalse(AppDelegate.ownerIsReading(activeSince: now, windowRestoredAt: nil, pageWindowIsShown: true, now: now))
    }

    func testAWindowRestoredLessThanOneSecondAgoIsNotBeingRead() {
        XCTAssertFalse(AppDelegate.ownerIsReading(
            activeSince: now.addingTimeInterval(-3600), windowRestoredAt: now.addingTimeInterval(-0.999), pageWindowIsShown: true, now: now
        ))
    }

    func testAWindowRestoredOneSecondAgoIsBeingRead() {
        XCTAssertTrue(AppDelegate.ownerIsReading(
            activeSince: now.addingTimeInterval(-3600), windowRestoredAt: now.addingTimeInterval(-1), pageWindowIsShown: true, now: now
        ))
    }

    func testAnAppThatCameToFrontAfterTheWindowWasRestoredCountsFromComingToFront() {
        XCTAssertFalse(AppDelegate.ownerIsReading(
            activeSince: now.addingTimeInterval(-0.5), windowRestoredAt: now.addingTimeInterval(-3600), pageWindowIsShown: true, now: now
        ))
    }

    func testAnAppInFrontWithoutAShownPageWindowIsNotBeingRead() {
        XCTAssertFalse(AppDelegate.ownerIsReading(activeSince: now.addingTimeInterval(-3600), windowRestoredAt: nil, pageWindowIsShown: false, now: now))
    }
}
