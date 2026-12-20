import Combine
import XCTest
@testable import ReplyBrowser

@MainActor
final class AppModelTests: XCTestCase {
    private var root: URL!
    private var stateDirectory: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        stateDirectory = root.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func makePage(_ name: String) throws -> URL {
        let directory = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let html = directory.appendingPathComponent("question.html")
        try Data("<title>\(name)</title>".utf8).write(to: html)
        return html
    }

    private func makeModel() -> AppModel {
        AppModel(stateDirectory: stateDirectory)
    }

    func testOpeningTheSameFileTwiceKeepsOneTabAndReloadsIt() throws {
        let model = makeModel()
        let page = try makePage("a")

        model.open(page)
        model.open(page)

        XCTAssertEqual(model.tabs.count, 1)
        let tab = try XCTUnwrap(model.tabs.first)
        XCTAssertEqual(model.selection, tab.id)
        XCTAssertEqual(model.reloadCounts[tab.id], 1)
    }

    func testOpenSelectsTheOpenedTab() throws {
        let model = makeModel()
        let second = try makePage("b")

        model.open(try makePage("a"))
        model.open(second)

        XCTAssertEqual(model.selectedTab?.fileURL, second.standardizedFileURL)
    }

    func testOpenKeepingSelectionAddsTheTabWithoutChangingTheSelectedTab() throws {
        let model = makeModel()
        let reading = try makePage("a")
        let arrived = try makePage("b")
        model.open(reading)

        model.open(arrived, keepingSelection: true)

        XCTAssertEqual(model.tabs.map(\.fileURL), [reading.standardizedFileURL, arrived.standardizedFileURL])
        XCTAssertEqual(model.selectedTab?.fileURL, reading.standardizedFileURL)
    }

    func testOpenKeepingSelectionSelectsTheOpenedTabWhenNoTabIsSelected() throws {
        let model = makeModel()
        let arrived = try makePage("a")

        model.open(arrived, keepingSelection: true)

        XCTAssertEqual(model.selectedTab?.fileURL, arrived.standardizedFileURL)
    }

    func testOpenKeepingSelectionReloadsAnAlreadyOpenPageWithoutSelectingIt() throws {
        let model = makeModel()
        let arrived = try makePage("a")
        let reading = try makePage("b")
        model.open(arrived)
        model.open(reading)

        model.open(arrived, keepingSelection: true)

        XCTAssertEqual(model.tabs.count, 2)
        XCTAssertEqual(model.reloadCounts[try XCTUnwrap(model.tabs.first).id], 1)
        XCTAssertEqual(model.selectedTab?.fileURL, reading.standardizedFileURL)
    }

    func testATabOpenedKeepingSelectionSurvivesARestart() throws {
        let reading = try makePage("a")
        let arrived = try makePage("b")
        let model = makeModel()
        model.open(reading)
        model.open(arrived, keepingSelection: true)

        let restarted = makeModel()

        XCTAssertEqual(restarted.tabs.map(\.fileURL), [reading.standardizedFileURL, arrived.standardizedFileURL])
        XCTAssertEqual(restarted.selectedTab?.fileURL, reading.standardizedFileURL)
    }

    func testSendWritesTheDraftAsAReplyAndClearsTheDraft() throws {
        let model = makeModel()
        let page = try makePage("a")
        model.open(page)
        let id = try XCTUnwrap(model.selection)
        model.setDraft("案 B", for: id)

        XCTAssertTrue(model.send(id))

        let replies = ReplyFiles.files(.reply, for: page)
        XCTAssertEqual(try replies.map { try String(contentsOf: $0, encoding: .utf8) }, ["案 B"])
        XCTAssertEqual(model.tabs.first?.draft, "")
        XCTAssertEqual(model.tabs.count, 1, "送信だけではタブを閉じない")
        XCTAssertEqual(ReplyFiles.files(.closed, for: page), [])
    }

    func testSendWithABlankDraftWritesNothing() throws {
        let model = makeModel()
        let page = try makePage("a")
        model.open(page)
        let id = try XCTUnwrap(model.selection)
        model.setDraft("  \n ", for: id)

        XCTAssertTrue(model.send(id))

        XCTAssertEqual(ReplyFiles.files(.reply, for: page), [])
    }

    func testCloseWritesAMarkerAndSelectsTheNextTab() throws {
        let model = makeModel()
        let first = try makePage("a")
        let second = try makePage("b")
        model.open(first)
        let firstID = try XCTUnwrap(model.selection)
        model.open(second)
        model.selection = firstID

        model.close(firstID)

        XCTAssertEqual(model.tabs.map(\.fileURL), [second.standardizedFileURL])
        XCTAssertEqual(model.selection, model.tabs.first?.id)
        XCTAssertEqual(ReplyFiles.files(.closed, for: first).count, 1)
        XCTAssertEqual(ReplyFiles.files(.closed, for: second), [])
    }

    /// 3 つのタブを開いたモデルと、開いた順のタブの id を返す。選んでいるのは最後に開いたタブ。
    private func makeModelWithThreeTabs() throws -> (model: AppModel, ids: [QuestionTab.ID]) {
        let model = makeModel()
        for name in ["a", "b", "c"] {
            model.open(try makePage(name))
        }
        return (model, model.tabs.map(\.id))
    }

    func testSelectTabMovesToTheNextAndThePreviousTab() throws {
        let (model, ids) = try makeModelWithThreeTabs()
        model.selection = ids[1]

        model.selectTab(offsetBy: 1)
        XCTAssertEqual(model.selection, ids[2])

        model.selectTab(offsetBy: -1)
        model.selectTab(offsetBy: -1)
        XCTAssertEqual(model.selection, ids[0])
    }

    func testSelectTabWrapsAroundAtBothEnds() throws {
        let (model, ids) = try makeModelWithThreeTabs()

        model.selectTab(offsetBy: 1)
        XCTAssertEqual(model.selection, ids[0], "最後のタブの次は先頭のタブ")

        model.selectTab(offsetBy: -1)
        XCTAssertEqual(model.selection, ids[2], "先頭のタブの前は最後のタブ")
    }

    func testSelectTabWithoutTabsSelectsNothing() {
        let model = makeModel()

        model.selectTab(offsetBy: 1)

        XCTAssertNil(model.selection)
    }

    func testSelectTabWithoutASelectionSelectsTheFirstTab() throws {
        let (model, ids) = try makeModelWithThreeTabs()
        model.selection = nil

        model.selectTab(offsetBy: -1)

        XCTAssertEqual(model.selection, ids[0])
    }

    func testSelectTabWithOneTabKeepsItSelected() throws {
        let model = makeModel()
        model.open(try makePage("a"))
        let id = try XCTUnwrap(model.selection)

        model.selectTab(offsetBy: 1)

        XCTAssertEqual(model.selection, id)
    }

    func testRequestCloseWithAnUnsentDraftAsksInsteadOfClosing() throws {
        let model = makeModel()
        let page = try makePage("a")
        model.open(page)
        let id = try XCTUnwrap(model.selection)
        model.setDraft("書きかけ", for: id)

        model.requestClose(id)

        XCTAssertEqual(model.closeConfirmation, id)
        XCTAssertEqual(model.tabs.count, 1)
        XCTAssertEqual(ReplyFiles.files(.closed, for: page), [])
    }

    func testRequestCloseWithoutADraftCloses() throws {
        let model = makeModel()
        let page = try makePage("a")
        model.open(page)
        let id = try XCTUnwrap(model.selection)

        model.requestClose(id)

        XCTAssertNil(model.closeConfirmation)
        XCTAssertEqual(model.tabs, [])
        XCTAssertEqual(ReplyFiles.files(.closed, for: page).count, 1)
    }

    func testSendAndCloseWritesTheReplyThenTheMarker() throws {
        let model = makeModel()
        let page = try makePage("a")
        model.open(page)
        let id = try XCTUnwrap(model.selection)
        model.setDraft("決定", for: id)

        model.sendAndClose(id)

        XCTAssertEqual(ReplyFiles.files(.reply, for: page).count, 1)
        XCTAssertEqual(ReplyFiles.files(.closed, for: page).count, 1)
        XCTAssertEqual(model.tabs, [])
    }

    func testSendAndCloseKeepsTheTabAndDraftWhenTheReplyCannotBeWritten() throws {
        let model = makeModel()
        let page = try makePage("a")
        model.open(page)
        let id = try XCTUnwrap(model.selection)
        model.setDraft("失いたくない返信", for: id)
        try FileManager.default.removeItem(at: page.deletingLastPathComponent())

        model.sendAndClose(id)

        XCTAssertEqual(model.tabs.first?.draft, "失いたくない返信")
        XCTAssertNotNil(model.errorMessage)
    }

    func testTabsAndDraftsSurviveARestart() throws {
        let page = try makePage("a")
        let gone = try makePage("gone")
        let before = makeModel()
        before.open(gone)
        before.open(page)
        let id = try XCTUnwrap(before.selection)
        before.setTitle("どの案にするか", for: id)
        before.setDraft("書きかけ", for: id)
        try FileManager.default.removeItem(at: gone)

        let after = makeModel()

        XCTAssertEqual(after.tabs.map(\.fileURL), [page.standardizedFileURL], "HTML が消えたページは戻さない")
        XCTAssertEqual(after.tabs.first?.title, "どの案にするか")
        XCTAssertEqual(after.tabs.first?.draft, "書きかけ")
        XCTAssertEqual(after.selection, id)
    }

    func testCopiedTextFillsAnEmptyDraft() {
        XCTAssertEqual(AppModel.draft(afterCopying: "答え", current: " \n", previousCopied: ""), "答え")
    }

    func testCopyingAgainReplacesThePreviousCopyAndKeepsWhatTheOwnerAdded() {
        let result = AppModel.draft(afterCopying: "答え 2", current: "答え 1\n\n補足です", previousCopied: "答え 1")

        XCTAssertEqual(result, "答え 2\n\n補足です")
    }

    func testCopiedTextIsAppendedWhenTheOwnerWroteSomethingElse() {
        let result = AppModel.draft(afterCopying: "答え", current: "先に書いた文", previousCopied: "")

        XCTAssertEqual(result, "先に書いた文\n\n答え")
    }

    func testReceiveCopiedTextTwiceLeavesOnlyTheLatestCopy() throws {
        let model = makeModel()
        model.open(try makePage("a"))
        let id = try XCTUnwrap(model.selection)

        model.receiveCopiedText("1 回目", for: id)
        model.receiveCopiedText("2 回目", for: id)

        XCTAssertEqual(model.tabs.first?.draft, "2 回目")
    }

    /// テストが進める時計。`AppModel` に渡して、タブを開いた時刻と閉じた印の時刻の前後を決める。
    private final class Clock {
        /// `AppModel` が今の時刻として読む値。
        var now = Date(timeIntervalSince1970: 1_000_000)
    }

    func testSyncRemovesATabClosedOutsideTheAppWithoutAddingAMarker() throws {
        let clock = Clock()
        let model = AppModel(stateDirectory: stateDirectory, now: { clock.now })
        let closedOutside = try makePage("a")
        let stillOpen = try makePage("b")
        model.open(closedOutside)
        model.open(stillOpen)
        model.selection = model.tabs[0].id
        try ReplyFiles.writeClosedMarker(for: closedOutside, now: clock.now.addingTimeInterval(1))

        model.syncWithFiles()

        XCTAssertEqual(model.tabs.map(\.fileURL), [stillOpen.standardizedFileURL])
        XCTAssertEqual(model.selectedTab?.fileURL, stillOpen.standardizedFileURL)
        XCTAssertEqual(ReplyFiles.files(.closed, for: closedOutside).count, 1, "外で閉じられたタブに、閉じた印を足さない")
        XCTAssertEqual(AppModel(stateDirectory: stateDirectory).tabs.map(\.fileURL), [stillOpen.standardizedFileURL], "外したことを保存する")
    }

    func testCloseOfATabAlreadyClosedOutsideTheAppDoesNotAddASecondMarker() throws {
        let clock = Clock()
        let model = AppModel(stateDirectory: stateDirectory, now: { clock.now })
        let page = try makePage("a")
        model.open(page)
        try ReplyFiles.writeClosedMarker(for: page, now: clock.now.addingTimeInterval(1))

        model.close(model.tabs[0].id)

        XCTAssertEqual(model.tabs.count, 0)
        XCTAssertEqual(ReplyFiles.files(.closed, for: page).count, 1)
    }

    func testSendToATabAlreadyClosedOutsideTheAppWritesNoReplyAndReportsIt() throws {
        let clock = Clock()
        let model = AppModel(stateDirectory: stateDirectory, now: { clock.now })
        let page = try makePage("a")
        model.open(page)
        model.setDraft("閉じた後の返信", for: model.tabs[0].id)
        try ReplyFiles.writeClosedMarker(for: page, now: clock.now.addingTimeInterval(1))

        XCTAssertFalse(model.send(model.tabs[0].id))

        XCTAssertEqual(ReplyFiles.files(.reply, for: page).count, 0, "閉じた印より後の返信は agent が読まないため、書かない")
        XCTAssertNotNil(model.errorMessage)
    }

    func testAttachImageWritesTheImageNextToThePageAndLeavesTheDraftAndTheTab() throws {
        let model = makeModel()
        let page = try makePage("a")
        model.open(page)
        let id = model.tabs[0].id
        model.setDraft("書きかけ", for: id)
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01])

        let file = try XCTUnwrap(model.attachImage(png: png, tabID: id))

        XCTAssertEqual(file.deletingLastPathComponent().standardizedFileURL.path, page.deletingLastPathComponent().standardizedFileURL.path)
        XCTAssertTrue(file.lastPathComponent.hasPrefix("question.image-"))
        XCTAssertEqual(file.pathExtension, "png")
        XCTAssertEqual(try Data(contentsOf: file), png)
        XCTAssertEqual(model.tabs.map(\.draft), ["書きかけ"], "返信欄の文へ入れるのは画面の側で、ここでは変えない")
        XCTAssertEqual(model.replyCount(for: model.tabs[0]), 0)
        XCTAssertNil(model.errorMessage)
    }

    func testAttachImageToATabAlreadyClosedOutsideTheAppWritesNoImageAndReportsIt() throws {
        let clock = Clock()
        let model = AppModel(stateDirectory: stateDirectory, now: { clock.now })
        let page = try makePage("a")
        model.open(page)
        try ReplyFiles.writeClosedMarker(for: page, now: clock.now.addingTimeInterval(1))

        XCTAssertNil(model.attachImage(png: Data([0x89, 0x50, 0x4E, 0x47]), tabID: model.tabs[0].id))

        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: page.deletingLastPathComponent().path).filter { $0.contains(".image-") },
            []
        )
        XCTAssertNotNil(model.errorMessage)
    }

    func testAttachImageReportsWhenTheDirectoryOfThePageIsGone() throws {
        let model = makeModel()
        let page = try makePage("a")
        model.open(page)
        try FileManager.default.removeItem(at: page.deletingLastPathComponent())

        XCTAssertNil(model.attachImage(png: Data([0x89, 0x50, 0x4E, 0x47]), tabID: model.tabs[0].id))

        XCTAssertNotNil(model.errorMessage)
    }

    func testAttachmentTextPutsThePathOnItsOwnLine() {
        XCTAssertEqual(AppModel.attachmentText(path: "/q/a.png", after: ""), "/q/a.png\n", "空の返信欄では、前に改行を足さない")
        XCTAssertEqual(AppModel.attachmentText(path: "/q/a.png", after: "1 行目\n"), "/q/a.png\n", "行の先頭では、前に改行を足さない")
        XCTAssertEqual(AppModel.attachmentText(path: "/q/a.png", after: "これです"), "\n/q/a.png\n", "行の途中では、改行してから入れる")
    }

    func testSyncWithdrawsTheCloseConfirmationOfATabClosedOutsideTheApp() throws {
        let clock = Clock()
        let model = AppModel(stateDirectory: stateDirectory, now: { clock.now })
        let closedOutside = try makePage("a")
        model.open(closedOutside)
        model.open(try makePage("b"))
        model.setDraft("書きかけ", for: model.tabs[0].id)
        model.requestClose(model.tabs[0].id)
        XCTAssertEqual(model.closeConfirmation, model.tabs[0].id)
        try ReplyFiles.writeClosedMarker(for: closedOutside, now: clock.now.addingTimeInterval(1))

        model.syncWithFiles()

        XCTAssertNil(model.closeConfirmation, "一覧に無いタブの確認を残さない")
    }

    func testSyncKeepsTheCloseConfirmationOfATabThatIsStillOpen() throws {
        let clock = Clock()
        let model = AppModel(stateDirectory: stateDirectory, now: { clock.now })
        let closedOutside = try makePage("a")
        model.open(closedOutside)
        model.open(try makePage("b"))
        model.setDraft("書きかけ", for: model.tabs[1].id)
        model.requestClose(model.tabs[1].id)
        try ReplyFiles.writeClosedMarker(for: closedOutside, now: clock.now.addingTimeInterval(1))

        model.syncWithFiles()

        XCTAssertEqual(model.closeConfirmation, model.tabs[0].id, "ほかのタブが外で閉じられても、開いているタブの確認は残す")
    }

    func testSyncKeepsATabWhoseClosedMarkerIsFromBeforeItWasOpened() throws {
        let clock = Clock()
        let model = AppModel(stateDirectory: stateDirectory, now: { clock.now })
        let page = try makePage("a")
        try ReplyFiles.writeClosedMarker(for: page, now: clock.now.addingTimeInterval(-1))
        try ReplyFiles.writeClosedMarker(for: page, now: clock.now)
        model.open(page)

        model.syncWithFiles()

        XCTAssertEqual(model.tabs.map(\.fileURL), [page.standardizedFileURL])
    }

    func testOpeningAPageClosedOutsideTheAppOpensItAsANewTab() throws {
        let clock = Clock()
        let model = AppModel(stateDirectory: stateDirectory, now: { clock.now })
        let page = try makePage("a")
        model.open(page)
        let first = try XCTUnwrap(model.tabs.first)
        model.setDraft("前の回の書きかけ", for: first.id)
        try ReplyFiles.writeClosedMarker(for: page, now: clock.now.addingTimeInterval(1))
        clock.now = clock.now.addingTimeInterval(2)

        model.open(page)
        model.syncWithFiles()

        let reopened = try XCTUnwrap(model.tabs.first)
        XCTAssertEqual(model.tabs.count, 1)
        XCTAssertNotEqual(reopened.id, first.id)
        XCTAssertEqual(reopened.draft, "")
        XCTAssertEqual(reopened.openedAt, ReplyFiles.timestamp(clock.now))
    }

    func testTabsSavedWithoutOpenedAtAreRestoredAsOpenedAtTheRestore() throws {
        let clock = Clock()
        let page = try makePage("a")
        try ReplyFiles.writeClosedMarker(for: page, now: clock.now.addingTimeInterval(-1))
        let id = UUID()
        try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: [
            "tabs": [["id": id.uuidString, "fileURL": page.standardizedFileURL.absoluteString, "title": "前の版のタブ", "draft": "書きかけ", "copiedText": ""]],
            "selection": id.uuidString,
        ] as [String: Any]).write(to: stateDirectory.appendingPathComponent("tabs.json"))

        let model = AppModel(stateDirectory: stateDirectory, now: { clock.now })
        model.syncWithFiles()

        XCTAssertEqual(model.tabs.map(\.draft), ["書きかけ"], "開いた時刻の無いタブを、前の回の閉じた印で外さない")
        XCTAssertEqual(model.tabs.first?.openedAt, ReplyFiles.timestamp(clock.now))
        XCTAssertEqual(model.closedTabs, [], "閉じたタブの一覧を持たない版が保存した状態も読む")
    }

    func testSavedStateCarriesWhatOtherScreensReadToListTheOpenPages() throws {
        let clock = Clock()
        let model = AppModel(stateDirectory: stateDirectory, now: { clock.now })
        let page = try makePage("a")
        model.open(page)
        let id = try XCTUnwrap(model.selection)
        model.setTitle("どの案にするか", for: id)
        model.setDraft("書きかけ", for: id)

        let tab = try XCTUnwrap(
            ((try JSONSerialization.jsonObject(with: Data(contentsOf: stateDirectory.appendingPathComponent("tabs.json"))) as? [String: Any])?["tabs"]
                as? [[String: Any]])?.first
        )

        XCTAssertEqual(tab["id"] as? String, id.uuidString)
        XCTAssertEqual(tab["fileURL"] as? String, page.standardizedFileURL.absoluteString)
        XCTAssertEqual(tab["title"] as? String, "どの案にするか")
        XCTAssertEqual(tab["draft"] as? String, "書きかけ")
        XCTAssertEqual(tab["openedAt"] as? String, ReplyFiles.timestamp(clock.now))
    }

    func testSyncAnnouncesAChangeOnlyWhenARepliesCountChanged() throws {
        let model = makeModel()
        let page = try makePage("a")
        model.open(page)
        model.syncWithFiles()
        var changes = 0
        let observation = model.objectWillChange.sink { changes += 1 }
        defer { observation.cancel() }

        model.syncWithFiles()
        XCTAssertEqual(changes, 0, "何も変わっていなければ、表示を更新させない")

        try ReplyFiles.writeReply("外の画面から送った返信", for: page)
        model.syncWithFiles()
        XCTAssertEqual(changes, 1)
    }

    /// ページを作る側が書く形で、page に kind の印 (`question.<kind>-<時刻>.txt`) を content の中身で書く。
    // delivered の印と理由の無い undelivered は中身が空のため、空を既定にする。
    private func writeDeliveryMarker(kind: ReplyFiles.Kind, page: URL, content: String = "", date: Date) throws {
        try Data(content.utf8).write(
            to: page.deletingLastPathComponent().appendingPathComponent("question.\(kind.rawValue)-\(ReplyFiles.timestamp(date)).txt")
        )
    }

    func testAClosedTabIsShownAsUndeliveredUntilDeliveredIsWritten() throws {
        let clock = Clock()
        let model = AppModel(stateDirectory: stateDirectory, now: { clock.now })
        let page = try makePage("a")
        model.open(page)
        let id = try XCTUnwrap(model.selection)
        clock.now.addTimeInterval(1)
        model.close(id)
        model.syncWithFiles()
        XCTAssertEqual(model.closedTabs.map(\.id), [id])
        XCTAssertEqual(model.undeliveredReasons, [:], "届いていないと書かれるまでは出さない")

        try writeDeliveryMarker(kind: .undelivered, page: page, content: "入力欄が空でない (input_not_empty)", date: clock.now.addingTimeInterval(1))
        model.syncWithFiles()
        XCTAssertEqual(model.undeliveredReasons, [id: "入力欄が空でない (input_not_empty)"])

        let restarted = AppModel(stateDirectory: stateDirectory, now: { clock.now })
        restarted.syncWithFiles()
        XCTAssertEqual(restarted.undeliveredReasons, [id: "入力欄が空でない (input_not_empty)"], "アプリを起動し直しても出し続ける")
        let restartedAgain = AppModel(stateDirectory: stateDirectory, now: { clock.now })
        restartedAgain.syncWithFiles()
        XCTAssertEqual(restartedAgain.undeliveredReasons, [id: "入力欄が空でない (input_not_empty)"], "操作を挟まずにもう一度起動し直しても出し続ける")

        try writeDeliveryMarker(kind: .delivered, page: page, date: clock.now.addingTimeInterval(2))
        model.syncWithFiles()
        XCTAssertEqual(model.undeliveredReasons, [:])
        XCTAssertEqual(model.closedTabs, [], "届いたページは見るのをやめる")
        XCTAssertEqual(AppModel(stateDirectory: stateDirectory).closedTabs, [], "見るのをやめたことを保存する")
    }

    func testATabClosedOutsideTheAppIsAlsoWatchedForDelivery() throws {
        let clock = Clock()
        let model = AppModel(stateDirectory: stateDirectory, now: { clock.now })
        let page = try makePage("a")
        model.open(page)
        let id = try XCTUnwrap(model.selection)
        try ReplyFiles.writeClosedMarker(for: page, now: clock.now.addingTimeInterval(1))
        try writeDeliveryMarker(kind: .undelivered, page: page, content: "確認の画面が出ている", date: clock.now.addingTimeInterval(2))

        model.syncWithFiles()

        XCTAssertEqual(model.tabs, [])
        XCTAssertEqual(model.undeliveredReasons, [id: "確認の画面が出ている"])
    }

    func testUndeliveredStaysAfterTheWatchLimitUntilDismissed() throws {
        let clock = Clock()
        let model = AppModel(stateDirectory: stateDirectory, now: { clock.now })
        let page = try makePage("a")
        model.open(page)
        let id = try XCTUnwrap(model.selection)
        clock.now.addTimeInterval(1)
        model.close(id)
        try writeDeliveryMarker(kind: .undelivered, page: page, content: "入力欄が空でない", date: clock.now.addingTimeInterval(1))
        clock.now.addTimeInterval(AppModel.deliveryWatchLimit + 60)

        model.syncWithFiles()
        XCTAssertEqual(model.undeliveredReasons, [id: "入力欄が空でない"], "見張りが諦めて届かないままのページは、上限を過ぎても出し続ける")

        model.dismissUndelivered(tabID: id)
        XCTAssertEqual(model.undeliveredReasons, [:])
        XCTAssertEqual(model.closedTabs, [])
        let restarted = AppModel(stateDirectory: stateDirectory, now: { clock.now })
        restarted.syncWithFiles()
        XCTAssertEqual(restarted.undeliveredReasons, [:], "消したことを保存する")
    }

    func testAClosedTabWithoutAnyDeliveryMarkerIsDroppedAfterTheWatchLimit() throws {
        let clock = Clock()
        let model = AppModel(stateDirectory: stateDirectory, now: { clock.now })
        model.open(try makePage("a"))
        clock.now.addTimeInterval(1)
        model.close(try XCTUnwrap(model.selection))

        clock.now.addTimeInterval(AppModel.deliveryWatchLimit)
        model.syncWithFiles()
        XCTAssertEqual(model.closedTabs.count, 1, "閉じてからちょうど上限の時は、まだ見続ける")

        clock.now.addTimeInterval(1)
        model.syncWithFiles()
        XCTAssertEqual(model.closedTabs, [], "届け先の見張りが無いページを見続けない")
    }

    func testAClosedTabWhosePageIsGoneIsDropped() throws {
        let model = makeModel()
        let page = try makePage("a")
        model.open(page)
        model.close(try XCTUnwrap(model.selection))
        try writeDeliveryMarker(kind: .undelivered, page: page, content: "入力欄が空でない", date: Date().addingTimeInterval(1))
        try FileManager.default.removeItem(at: page)

        model.syncWithFiles()

        XCTAssertEqual(model.closedTabs, [])
        XCTAssertEqual(model.undeliveredReasons, [:])
    }

    func testClosingTheSamePageAgainReplacesThePreviousClosedTab() throws {
        let clock = Clock()
        let model = AppModel(stateDirectory: stateDirectory, now: { clock.now })
        let page = try makePage("a")
        model.open(page)
        clock.now.addTimeInterval(1)
        model.close(try XCTUnwrap(model.selection))
        try writeDeliveryMarker(kind: .undelivered, page: page, content: "前の回", date: clock.now.addingTimeInterval(1))
        clock.now.addTimeInterval(2)
        model.open(page)
        let reopened = try XCTUnwrap(model.selection)
        clock.now.addTimeInterval(1)
        model.close(reopened)

        model.syncWithFiles()

        XCTAssertEqual(model.closedTabs.map(\.id), [reopened])
        XCTAssertEqual(model.undeliveredReasons, [:], "前の回の印は、開き直したタブでは数えない")
    }

    func testClosingTwoPagesKeepsBothInClosedOrderAndDismissingOneKeepsTheOther() throws {
        let clock = Clock()
        let model = AppModel(stateDirectory: stateDirectory, now: { clock.now })
        let pageA = try makePage("a")
        let pageB = try makePage("b")
        model.open(pageA)
        let idA = try XCTUnwrap(model.selection)
        model.open(pageB)
        let idB = try XCTUnwrap(model.selection)
        clock.now.addTimeInterval(1)
        model.close(idA)
        model.close(idB)
        try writeDeliveryMarker(kind: .undelivered, page: pageA, content: "a の理由", date: clock.now.addingTimeInterval(1))
        try writeDeliveryMarker(kind: .undelivered, page: pageB, content: "b の理由", date: clock.now.addingTimeInterval(1))

        model.syncWithFiles()
        XCTAssertEqual(model.closedTabs.map(\.id), [idA, idB])
        XCTAssertEqual(model.undeliveredReasons, [idA: "a の理由", idB: "b の理由"])

        model.dismissUndelivered(tabID: idA)
        XCTAssertEqual(model.closedTabs.map(\.id), [idB])
        XCTAssertEqual(model.undeliveredReasons, [idB: "b の理由"], "消したものだけを外す")
    }

    func testRestoringDropsClosedTabsWhosePageIsGone() throws {
        let model = makeModel()
        let page = try makePage("a")
        model.open(page)
        model.close(try XCTUnwrap(model.selection))
        XCTAssertEqual(model.closedTabs.count, 1)
        try FileManager.default.removeItem(at: page)

        XCTAssertEqual(AppModel(stateDirectory: stateDirectory).closedTabs, [], "起動し直した時点で、HTML が消えた閉じたタブを戻さない")
    }

    func testReopeningAClosedPageRemovesItFromTheUndeliveredList() throws {
        let clock = Clock()
        let model = AppModel(stateDirectory: stateDirectory, now: { clock.now })
        let page = try makePage("a")
        model.open(page)
        clock.now.addTimeInterval(1)
        model.close(try XCTUnwrap(model.selection))
        try writeDeliveryMarker(kind: .undelivered, page: page, content: "入力欄が空でない", date: clock.now.addingTimeInterval(1))
        model.syncWithFiles()
        XCTAssertEqual(model.undeliveredReasons.count, 1)

        clock.now.addTimeInterval(2)
        model.open(page)

        XCTAssertEqual(model.closedTabs, [], "開いているページを、閉じた質問の一覧に出さない")
        XCTAssertEqual(model.undeliveredReasons, [:])
        XCTAssertEqual(AppModel(stateDirectory: stateDirectory, now: { clock.now }).closedTabs, [], "外したことを保存する")
    }

    func testAClosedTabDoesNotKeepTheDiscardedDraft() throws {
        let model = makeModel()
        model.open(try makePage("a"))
        let id = try XCTUnwrap(model.selection)
        model.setDraft("送らなかった下書き", for: id)
        model.receiveCopiedText("コピーした文", for: id)
        model.close(id)

        XCTAssertEqual(model.closedTabs.map(\.draft), [""])
        XCTAssertEqual(model.closedTabs.map(\.copiedText), [""])
        XCTAssertEqual(AppModel(stateDirectory: stateDirectory).closedTabs.map(\.draft), [""], "送らなかった下書きを保存しない")
    }
}
