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
}
