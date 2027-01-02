import XCTest
@testable import ReplyBrowser

/// アプリが前面になったのを、ページを渡した `open -a` によるものとみなすかの判定を確かめる。
final class ArrivalBroughtToFrontTests: XCTestCase {
    /// ページを受け取った時刻。
    private let arrivedAt = Date(timeIntervalSince1970: 1_000_000)

    func testComingToFrontJustBeforeTheArrivalIsByTheArrival() {
        XCTAssertTrue(AppDelegate.arrivalBroughtToFront(activeSince: arrivedAt.addingTimeInterval(-0.999), arrivedAt: arrivedAt))
    }

    /// 前面になった知らせが、ページより後に届くことがある。
    func testComingToFrontJustAfterTheArrivalIsByTheArrival() {
        XCTAssertTrue(AppDelegate.arrivalBroughtToFront(activeSince: arrivedAt.addingTimeInterval(0.999), arrivedAt: arrivedAt))
    }

    func testAnAppInFrontOneSecondBeforeTheArrivalWasBroughtByTheOwner() {
        XCTAssertFalse(AppDelegate.arrivalBroughtToFront(activeSince: arrivedAt.addingTimeInterval(-1), arrivedAt: arrivedAt))
    }

    func testAnAppThatCameToFrontOneSecondAfterTheArrivalWasBroughtByTheOwner() {
        XCTAssertFalse(AppDelegate.arrivalBroughtToFront(activeSince: arrivedAt.addingTimeInterval(1), arrivedAt: arrivedAt))
    }
}
