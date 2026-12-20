import XCTest
@testable import ReplyBrowser

final class ReplyFilesTests: XCTestCase {
    private var directory: URL!
    private var html: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        html = directory.appendingPathComponent("question.html")
        try Data("<title>q</title>".utf8).write(to: html)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    func testTimestampIsSortableLocalTimeWithMilliseconds() throws {
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        // 2026-12-09 01:02:03.500 UTC (ミリ秒は 2 進数で正確に表せる値にする)
        let date = Date(timeIntervalSince1970: 1_796_778_123.5)
        XCTAssertEqual(ReplyFiles.timestamp(date, timeZone: tokyo), "20261209-100203-500")
    }

    func testWriteReplyCreatesFileNextToHTMLWithTheReplyAsContent() throws {
        let now = Date(timeIntervalSince1970: 1_796_778_123.5)
        let url = try ReplyFiles.writeReply("案 A にします\n理由: 速い", for: html, now: now)

        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL.path, directory.standardizedFileURL.path)
        XCTAssertEqual(url.lastPathComponent, "question.reply-\(ReplyFiles.timestamp(now)).txt")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "案 A にします\n理由: 速い")
    }

    func testRepliesAtTheSameInstantAreBothKept() throws {
        let now = Date(timeIntervalSince1970: 1_796_778_123.5)
        let first = try ReplyFiles.writeReply("1 件目", for: html, now: now)
        let second = try ReplyFiles.writeReply("2 件目", for: html, now: now)

        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "1 件目")
        XCTAssertEqual(try String(contentsOf: second, encoding: .utf8), "2 件目")
        XCTAssertEqual(ReplyFiles.files(.reply, for: html).count, 2)
    }

    func testFilesReturnsOnlyTheKindOfThePageInTimeOrder() throws {
        let other = directory.appendingPathComponent("question2.html")
        try Data().write(to: other)
        let late = try ReplyFiles.writeReply("後", for: html, now: Date(timeIntervalSince1970: 2_000))
        let early = try ReplyFiles.writeReply("先", for: html, now: Date(timeIntervalSince1970: 1_000))
        try ReplyFiles.writeReply("別のページ", for: other, now: Date(timeIntervalSince1970: 1_500))
        let marker = try ReplyFiles.writeClosedMarker(for: html, now: Date(timeIntervalSince1970: 3_000))

        XCTAssertEqual(ReplyFiles.files(.reply, for: html), [early, late])
        XCTAssertEqual(ReplyFiles.files(.closed, for: html), [marker])
    }

    func testWriteImageCreatesAPNGFileNextToHTMLAndKeepsImagesAtTheSameInstant() throws {
        let now = Date(timeIntervalSince1970: 1_796_778_123.5)
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01])
        let first = try ReplyFiles.writeImage(png: png, html: html, now: now)
        let second = try ReplyFiles.writeImage(png: png, html: html, now: now)

        XCTAssertEqual(first.deletingLastPathComponent().standardizedFileURL.path, directory.standardizedFileURL.path)
        XCTAssertEqual(first.lastPathComponent, "question.image-\(ReplyFiles.timestamp(now)).png")
        XCTAssertEqual(second.lastPathComponent, "question.image-\(ReplyFiles.timestamp(now))-2.png")
        XCTAssertEqual(try Data(contentsOf: first), png)
        XCTAssertEqual(ReplyFiles.files(.reply, for: html).count, 0, "画像は返信に数えない")
        XCTAssertEqual(ReplyFiles.files(.closed, for: html).count, 0, "画像は閉じた印に数えない")
    }

    func testClosedMarkerIsEmpty() throws {
        let marker = try ReplyFiles.writeClosedMarker(for: html, now: Date(timeIntervalSince1970: 1_000))

        XCTAssertTrue(marker.lastPathComponent.hasPrefix("question.closed-"))
        XCTAssertEqual(try Data(contentsOf: marker).count, 0)
    }

    func testWriteReplyThrowsWhenTheDirectoryIsGone() throws {
        let missing = directory.appendingPathComponent("missing/question.html")

        XCTAssertThrowsError(try ReplyFiles.writeReply("返信", for: missing))
    }

    func testIsClosedIsTrueOnlyForAMarkerLaterThanTheGivenTime() throws {
        let opened = Date(timeIntervalSince1970: 2_000)
        let openedAt = ReplyFiles.timestamp(opened)
        XCTAssertFalse(ReplyFiles.isClosed(html: html, openedAt: openedAt), "閉じた印が無い")

        try ReplyFiles.writeClosedMarker(for: html, now: opened.addingTimeInterval(-0.5))
        XCTAssertFalse(ReplyFiles.isClosed(html: html, openedAt: openedAt), "開く前の閉じた印")
        try ReplyFiles.writeClosedMarker(for: html, now: opened)
        try ReplyFiles.writeClosedMarker(for: html, now: opened)
        XCTAssertFalse(ReplyFiles.isClosed(html: html, openedAt: openedAt), "開いた時刻と同じ時刻の閉じた印 (同じ時刻の 2 つ目は名前に連番が付く)")
        try ReplyFiles.writeReply("返信は閉じた印ではない", for: html, now: opened.addingTimeInterval(1))
        XCTAssertFalse(ReplyFiles.isClosed(html: html, openedAt: openedAt))

        try ReplyFiles.writeClosedMarker(for: html, now: opened.addingTimeInterval(0.5))
        XCTAssertTrue(ReplyFiles.isClosed(html: html, openedAt: openedAt))
    }

    func testIsClosedIgnoresTheMarkersOfAnotherPageInTheSameDirectory() throws {
        let other = directory.appendingPathComponent("question2.html")
        try Data().write(to: other)
        try ReplyFiles.writeClosedMarker(for: other, now: Date(timeIntervalSince1970: 3_000))

        XCTAssertFalse(ReplyFiles.isClosed(html: html, openedAt: ReplyFiles.timestamp(Date(timeIntervalSince1970: 2_000))))
    }

    func testIsClosedIgnoresFilesOfAnotherPageWhoseNameStartsWithTheClosedPrefix() throws {
        let other = directory.appendingPathComponent("question.closed-x.html")
        try Data().write(to: other)
        try ReplyFiles.writeReply("r", for: other, now: Date(timeIntervalSince1970: 3_000))
        try ReplyFiles.writeClosedMarker(for: other, now: Date(timeIntervalSince1970: 3_000))

        XCTAssertFalse(ReplyFiles.isClosed(html: html, openedAt: ReplyFiles.timestamp(Date(timeIntervalSince1970: 2_000))))
    }

    func testFilesIgnoresRepliesOfAnotherPageWhoseNameStartsWithTheReplyPrefix() throws {
        let other = directory.appendingPathComponent("question.reply-x.html")
        try Data().write(to: other)
        try ReplyFiles.writeReply("別のページへの返信", for: other, now: Date(timeIntervalSince1970: 3_000))

        XCTAssertEqual(
            [try ReplyFiles.writeReply("このページへの返信", for: html, now: Date(timeIntervalSince1970: 3_000)).lastPathComponent],
            ReplyFiles.files(.reply, for: html).map(\.lastPathComponent)
        )
    }

    /// ページを作る側が書く形で、kind の印 (`question.<kind>-<時刻>.txt`) を content の中身で書く。
    // delivered の印と理由の無い undelivered は中身が空のため、空を既定にする。
    private func writeDeliveryMarker(kind: ReplyFiles.Kind, content: String = "", date: Date) throws {
        try Data(content.utf8).write(
            to: directory.appendingPathComponent("question.\(kind.rawValue)-\(ReplyFiles.timestamp(date)).txt"), options: .withoutOverwriting
        )
    }

    func testUndeliveredReasonIsTheFirstLineOfTheUndeliveredMarkerWhenOnlyItExists() throws {
        let opened = Date(timeIntervalSince1970: 2_000)
        let openedAt = ReplyFiles.timestamp(opened)
        XCTAssertNil(ReplyFiles.undeliveredReason(html: html, openedAt: openedAt), "印が無い")

        try writeDeliveryMarker(kind: .undelivered, content: "入力欄が空でない (input_not_empty)\n2 行目は出さない\n", date: opened.addingTimeInterval(1))

        XCTAssertEqual(ReplyFiles.undeliveredReason(html: html, openedAt: openedAt), "入力欄が空でない (input_not_empty)")
    }

    func testUndeliveredReasonIsNilWhenDeliveredIsWrittenAfterUndelivered() throws {
        let opened = Date(timeIntervalSince1970: 2_000)
        try writeDeliveryMarker(kind: .undelivered, content: "入力欄が空でない", date: opened.addingTimeInterval(1))
        try writeDeliveryMarker(kind: .delivered, date: opened.addingTimeInterval(2))

        XCTAssertNil(ReplyFiles.undeliveredReason(html: html, openedAt: ReplyFiles.timestamp(opened)))
    }

    func testUndeliveredReasonIsTheLatestReasonWhenUndeliveredIsWrittenAfterDelivered() throws {
        let opened = Date(timeIntervalSince1970: 2_000)
        try writeDeliveryMarker(kind: .undelivered, content: "入力欄が空でない", date: opened.addingTimeInterval(1))
        try writeDeliveryMarker(kind: .delivered, date: opened.addingTimeInterval(2))
        try writeDeliveryMarker(kind: .undelivered, content: "確認の画面が出ている", date: opened.addingTimeInterval(3))

        XCTAssertEqual(ReplyFiles.undeliveredReason(html: html, openedAt: ReplyFiles.timestamp(opened)), "確認の画面が出ている")
    }

    func testUndeliveredReasonTreatsDeliveredAtTheSameInstantAsDelivered() throws {
        let opened = Date(timeIntervalSince1970: 2_000)
        try writeDeliveryMarker(kind: .undelivered, content: "入力欄が空でない", date: opened.addingTimeInterval(1))
        try writeDeliveryMarker(kind: .delivered, date: opened.addingTimeInterval(1))

        XCTAssertNil(ReplyFiles.undeliveredReason(html: html, openedAt: ReplyFiles.timestamp(opened)))
    }

    func testUndeliveredReasonReadsTheSecondMarkerAtTheSameInstant() throws {
        let opened = Date(timeIntervalSince1970: 2_000)
        let undeliveredDate = opened.addingTimeInterval(1)
        try writeDeliveryMarker(kind: .undelivered, content: "1 つ目", date: undeliveredDate)
        try Data("同じ時刻の 2 つ目".utf8).write(
            to: directory.appendingPathComponent("question.undelivered-\(ReplyFiles.timestamp(undeliveredDate))-2.txt")
        )

        XCTAssertEqual(ReplyFiles.undeliveredReason(html: html, openedAt: ReplyFiles.timestamp(opened)), "同じ時刻の 2 つ目")
    }

    func testUndeliveredReasonIgnoresMarkersFromBeforeTheTabWasOpened() throws {
        let opened = Date(timeIntervalSince1970: 2_000)
        try writeDeliveryMarker(kind: .undelivered, content: "前の回", date: opened.addingTimeInterval(-1))

        XCTAssertNil(ReplyFiles.undeliveredReason(html: html, openedAt: ReplyFiles.timestamp(opened)))
    }

    func testUndeliveredReasonIgnoresMarkersOfAnotherPageInTheSameDirectory() throws {
        let opened = Date(timeIntervalSince1970: 2_000)
        try Data("別のページの理由".utf8).write(
            to: directory.appendingPathComponent("question2.undelivered-\(ReplyFiles.timestamp(opened.addingTimeInterval(1))).txt")
        )

        XCTAssertNil(ReplyFiles.undeliveredReason(html: html, openedAt: ReplyFiles.timestamp(opened)))
    }

    func testUndeliveredReasonIsEmptyWhenTheMarkerIsEmpty() throws {
        let opened = Date(timeIntervalSince1970: 2_000)
        try writeDeliveryMarker(kind: .undelivered, date: opened.addingTimeInterval(1))

        XCTAssertEqual(ReplyFiles.undeliveredReason(html: html, openedAt: ReplyFiles.timestamp(opened)), "", "理由が無くても、届いていないとみなす")
    }

    func testUndeliveredReasonTrimsSpacesAroundTheFirstLine() throws {
        let opened = Date(timeIntervalSince1970: 2_000)
        try writeDeliveryMarker(kind: .undelivered, content: "  入力欄が空でない  \n", date: opened.addingTimeInterval(1))

        XCTAssertEqual(ReplyFiles.undeliveredReason(html: html, openedAt: ReplyFiles.timestamp(opened)), "入力欄が空でない")
    }

    func testUndeliveredReasonIsEmptyWhenTheMarkerCannotBeReadAsUTF8() throws {
        let opened = Date(timeIntervalSince1970: 2_000)
        try Data([0xFF, 0xFE, 0xFD]).write(
            to: directory.appendingPathComponent("question.undelivered-\(ReplyFiles.timestamp(opened.addingTimeInterval(1))).txt")
        )

        XCTAssertEqual(ReplyFiles.undeliveredReason(html: html, openedAt: ReplyFiles.timestamp(opened)), "", "読めなくても、届いていないとみなす")
    }

    func testUndeliveredReasonIsEmptyWhenTheFirstLineIsEmpty() throws {
        let opened = Date(timeIntervalSince1970: 2_000)
        try writeDeliveryMarker(kind: .undelivered, content: "\n2 行目", date: opened.addingTimeInterval(1))

        XCTAssertEqual(ReplyFiles.undeliveredReason(html: html, openedAt: ReplyFiles.timestamp(opened)), "", "2 行目を理由にしない")
    }

    func testUndeliveredReasonComparesTheSequenceAtTheSameInstantAsANumber() throws {
        let opened = Date(timeIntervalSince1970: 2_000)
        let undeliveredAt = ReplyFiles.timestamp(opened.addingTimeInterval(1))
        try Data("9 つ目".utf8).write(to: directory.appendingPathComponent("question.undelivered-\(undeliveredAt)-9.txt"))
        try Data("10 つ目".utf8).write(to: directory.appendingPathComponent("question.undelivered-\(undeliveredAt)-10.txt"))

        XCTAssertEqual(ReplyFiles.undeliveredReason(html: html, openedAt: ReplyFiles.timestamp(opened)), "10 つ目")
    }

    func testUndeliveredReasonIsNilWhenTheOpenedTimeIsUnknown() throws {
        try writeDeliveryMarker(kind: .undelivered, content: "入力欄が空でない", date: Date(timeIntervalSince1970: 2_000))

        XCTAssertNil(ReplyFiles.undeliveredReason(html: html, openedAt: ""), "開いた時刻が分からないタブでは、どの時刻のファイルも数えない")
        XCTAssertFalse(ReplyFiles.isClosed(html: html, openedAt: ""))
    }
}
