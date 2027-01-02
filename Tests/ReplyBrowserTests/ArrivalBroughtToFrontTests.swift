import XCTest
@testable import ReplyBrowser

/// アプリが前面になったのを、ページを渡した `open -a` によるものとみなすかの判定を確かめる。
final class ArrivalBroughtToFrontTests: XCTestCase {
    /// ページを受け取った時刻。
    private let arrivedAt = Date(timeIntervalSince1970: 1_000_000)

    /// ページが届く直前 (1 秒より短い) に前面になったのは、ページを渡した `open -a` による。
    func testComingToFrontJustBeforeTheArrivalIsByTheArrival() {
        XCTAssertTrue(AppDelegate.arrivalBroughtToFront(activeSince: arrivedAt.addingTimeInterval(-0.999), arrivedAt: arrivedAt))
    }

    /// 前面になった知らせが、ページより後に届くことがある。
    func testComingToFrontJustAfterTheArrivalIsByTheArrival() {
        XCTAssertTrue(AppDelegate.arrivalBroughtToFront(activeSince: arrivedAt.addingTimeInterval(0.499), arrivedAt: arrivedAt))
    }

    /// ページが届くちょうど 1 秒前から前面にあったアプリは、owner が前面に出していた。
    func testAnAppInFrontOneSecondBeforeTheArrivalWasBroughtByTheOwner() {
        XCTAssertFalse(AppDelegate.arrivalBroughtToFront(activeSince: arrivedAt.addingTimeInterval(-1), arrivedAt: arrivedAt))
    }

    /// ページが届いてちょうど 0.5 秒後に前面になったアプリは、owner が前面に出した。
    func testAnAppThatCameToFrontHalfASecondAfterTheArrivalWasBroughtByTheOwner() {
        XCTAssertFalse(AppDelegate.arrivalBroughtToFront(activeSince: arrivedAt.addingTimeInterval(0.5), arrivedAt: arrivedAt))
    }
}
