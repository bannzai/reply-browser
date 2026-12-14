import XCTest

/// アプリを起動して、質問ページを開く → 答えが返信欄に入る → 送信して閉じる、を画面の操作で確かめる。
final class ReplyBrowserUITests: XCTestCase {
    private var root: URL!
    private var stateDirectory: URL!

    override func setUpWithError() throws {
        continueAfterFailure = false
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ReplyBrowserUITests-\(UUID().uuidString)", isDirectory: true)
        stateDirectory = root.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// 答えをクリップボードへ書くボタンを持つページ。html-plan の Copy response と同じ呼び出し方をする。
    private func makePage(title: String) throws -> URL {
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let html = directory.appendingPathComponent("question.html")
        let source = """
        <!doctype html>
        <html lang="ja"><head><meta charset="utf-8"><title>\(title)</title></head>
        <body>
          <h1>\(title)</h1>
          <button onclick="navigator.clipboard.writeText('answer from page').then(() => { document.getElementById('state').textContent = 'copied'; })">Copy response</button>
          <p id="state">not copied</p>
        </body></html>
        """
        try Data(source.utf8).write(to: html)
        return html
    }

    private func launch(opening page: URL?) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ReplyBrowserStateDirectory", stateDirectory.path, "-ApplePersistenceIgnoreState", "YES"]
        if let page {
            app.launchArguments += ["-ReplyBrowserOpenFile", page.path]
        }
        app.launch()
        return app
    }

    private func files(in directory: URL, containing word: String) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.contains(word) }.sorted().map { directory.appendingPathComponent($0) }
    }

    private func saveScreenshot(_ app: XCUIApplication, name: String) {
        let screenshot = app.windows.firstMatch.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testAnswerCopiedByThePageIsSentAsAReplyFileAndClosingWritesAMarker() throws {
        let page = try makePage(title: "Which plan")
        let app = launch(opening: page)

        XCTAssertTrue(app.outlines.staticTexts["Which plan"].waitForExistence(timeout: 20), "サイドバーにページの題が出る")
        let copy = app.webViews.buttons["Copy response"]
        XCTAssertTrue(copy.waitForExistence(timeout: 20))
        copy.click()

        let editor = app.textViews[AccessibilityID.replyEditor]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let filled = NSPredicate(format: "value CONTAINS %@", "answer from page")
        wait(for: [expectation(for: filled, evaluatedWith: editor)], timeout: 10)
        XCTAssertTrue(app.webViews.staticTexts["copied"].waitForExistence(timeout: 10), "ページ側の書き込みは成功として返る")

        editor.click()
        editor.typeKey(.downArrow, modifierFlags: .command)
        editor.typeText(" plus note")
        saveScreenshot(app, name: "reply-filled")

        app.buttons[AccessibilityID.sendAndCloseButton].click()

        XCTAssertTrue(app.staticTexts["質問はありません"].waitForExistence(timeout: 10), "閉じるとタブが一覧から消える")
        let directory = page.deletingLastPathComponent()
        let replies = files(in: directory, containing: ".reply-")
        XCTAssertEqual(replies.count, 1)
        XCTAssertEqual(try String(contentsOf: try XCTUnwrap(replies.first), encoding: .utf8), "answer from page plus note")
        XCTAssertEqual(files(in: directory, containing: ".closed-").count, 1)
        saveScreenshot(app, name: "empty")
    }

    func testSendKeepsTheTabOpenAndClosingWithoutADraftWritesOnlyAMarker() throws {
        let page = try makePage(title: "Second question")
        let app = launch(opening: page)
        let directory = page.deletingLastPathComponent()

        let editor = app.textViews[AccessibilityID.replyEditor]
        XCTAssertTrue(editor.waitForExistence(timeout: 20))
        editor.click()
        editor.typeText("first reply")
        app.buttons[AccessibilityID.sendButton].click()

        let sent = NSPredicate(format: "value CONTAINS %@", "1")
        wait(for: [expectation(for: sent, evaluatedWith: app.staticTexts[AccessibilityID.replyCount])], timeout: 10)
        XCTAssertEqual(files(in: directory, containing: ".reply-").count, 1)
        XCTAssertEqual(files(in: directory, containing: ".closed-").count, 0, "送信だけでは閉じた印を作らない")
        XCTAssertTrue(app.outlines.staticTexts["Second question"].exists, "送信の後もタブが一覧に残る")

        app.buttons[AccessibilityID.closeTabButton].click()

        XCTAssertTrue(app.staticTexts["質問はありません"].waitForExistence(timeout: 10))
        XCTAssertEqual(files(in: directory, containing: ".reply-").count, 1)
        XCTAssertEqual(files(in: directory, containing: ".closed-").count, 1)
    }

    func testOpenTabsAndDraftsComeBackAfterRelaunch() throws {
        let page = try makePage(title: "Kept question")
        let first = launch(opening: page)
        let editor = first.textViews[AccessibilityID.replyEditor]
        XCTAssertTrue(editor.waitForExistence(timeout: 20))
        editor.click()
        editor.typeText("unsent draft")
        first.terminate()

        let second = launch(opening: nil)

        XCTAssertTrue(second.outlines.staticTexts["Kept question"].waitForExistence(timeout: 20))
        let restored = second.textViews[AccessibilityID.replyEditor]
        XCTAssertTrue(restored.waitForExistence(timeout: 10))
        XCTAssertEqual(restored.value as? String, "unsent draft")
        XCTAssertEqual(files(in: page.deletingLastPathComponent(), containing: ".closed-").count, 0, "終了ではタブを閉じた扱いにしない")
    }

    /// ページの中のボタンを押して、キー入力の先をページ (WKWebView) にする。答えは返信欄に入る。
    private func focusPageByCopyingTheAnswer(_ app: XCUIApplication) {
        let copy = app.webViews.buttons["Copy response"]
        XCTAssertTrue(copy.waitForExistence(timeout: 20))
        copy.click()
        wait(
            for: [expectation(for: NSPredicate(format: "value CONTAINS %@", "answer from page"), evaluatedWith: app.textViews[AccessibilityID.replyEditor])],
            timeout: 10
        )
    }

    /// 返信のファイルが count 個になるまで待つ。
    private func waitForReplies(_ count: Int, in directory: URL) {
        wait(
            for: [expectation(for: NSPredicate { _, _ in self.files(in: directory, containing: ".reply-").count == count }, evaluatedWith: nil)],
            timeout: 10
        )
    }

    func testCommandReturnSendsTheReplyWhileTheReplyFieldHasFocus() throws {
        let page = try makePage(title: "Typed answer")
        let app = launch(opening: page)
        let directory = page.deletingLastPathComponent()

        let editor = app.textViews[AccessibilityID.replyEditor]
        XCTAssertTrue(editor.waitForExistence(timeout: 20))
        editor.click()
        editor.typeText("typed reply")
        app.typeKey(.return, modifierFlags: .command)

        waitForReplies(1, in: directory)
        XCTAssertEqual(try String(contentsOf: try XCTUnwrap(files(in: directory, containing: ".reply-").first), encoding: .utf8), "typed reply")
        XCTAssertEqual(files(in: directory, containing: ".closed-").count, 0, "⌘↩ は送信だけで、タブを閉じない")
    }

    func testCommandReturnSendsTheReplyWhileThePageHasFocus() throws {
        let page = try makePage(title: "Answer picked in the page")
        let app = launch(opening: page)
        let directory = page.deletingLastPathComponent()

        focusPageByCopyingTheAnswer(app)
        app.typeKey(.return, modifierFlags: .command)

        waitForReplies(1, in: directory)
        XCTAssertEqual(try String(contentsOf: try XCTUnwrap(files(in: directory, containing: ".reply-").first), encoding: .utf8), "answer from page")
    }

    /// 選んでいるタブの題はウインドウの題に出る。
    private func assertSelectedTab(_ title: String, in app: XCUIApplication, _ message: String) {
        XCTAssertTrue(app.windows.matching(NSPredicate(format: "title == %@", title)).firstMatch.waitForExistence(timeout: 10), message)
    }

    /// 2 つのページを開いた状態のアプリを返す。選んでいるのは後に開いた "Second tab"。
    private func launchWithTwoTabs() throws -> XCUIApplication {
        let first = launch(opening: try makePage(title: "First tab"))
        XCTAssertTrue(first.outlines.staticTexts["First tab"].waitForExistence(timeout: 20))
        first.terminate()
        let app = launch(opening: try makePage(title: "Second tab"))
        XCTAssertTrue(app.outlines.staticTexts["First tab"].waitForExistence(timeout: 20))
        assertSelectedTab("Second tab", in: app, "後に開いたページが選ばれている")
        return app
    }

    func testShiftCommandBracketsMoveBetweenTabsWhileThePageHasFocus() throws {
        let app = try launchWithTwoTabs()
        focusPageByCopyingTheAnswer(app)

        app.typeKey("[", modifierFlags: [.command, .shift])
        assertSelectedTab("First tab", in: app, "⇧⌘[ で前のタブへ移る")

        app.typeKey("]", modifierFlags: [.command, .shift])
        assertSelectedTab("Second tab", in: app, "⇧⌘] で次のタブへ移る")

        app.typeKey("]", modifierFlags: [.command, .shift])
        assertSelectedTab("First tab", in: app, "最後のタブの次は先頭のタブ")
    }

    func testShiftCommandBracketsMoveBetweenTabsWhileTheReplyFieldHasFocus() throws {
        let app = try launchWithTwoTabs()
        let editor = app.textViews[AccessibilityID.replyEditor]
        XCTAssertTrue(editor.waitForExistence(timeout: 20))
        editor.click()
        editor.typeText("draft of the second tab")

        app.typeKey("[", modifierFlags: [.command, .shift])
        assertSelectedTab("First tab", in: app, "⇧⌘[ で前のタブへ移る")
        XCTAssertEqual(app.textViews[AccessibilityID.replyEditor].value as? String, "", "移った先のタブの返信欄が出る")

        app.typeKey("]", modifierFlags: [.command, .shift])
        assertSelectedTab("Second tab", in: app, "⇧⌘] で次のタブへ移る")
        XCTAssertEqual(app.textViews[AccessibilityID.replyEditor].value as? String, "draft of the second tab", "書きかけの返信は残る")
    }

    /// 見た目の確認用: リポジトリに置いた見本のページを開いた画面を保存する。
    func testScreenshotOfSamplePages() throws {
        guard let fixtures = ProcessInfo.processInfo.environment["FIXTURES_DIR"] else {
            throw XCTSkip("FIXTURES_DIR が無い (xcodebuild に TEST_RUNNER_FIXTURES_DIR を渡した時だけ実行する)")
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: fixtures).filter { $0.hasSuffix(".html") }.sorted()
        XCTAssertFalse(names.isEmpty)
        var app: XCUIApplication?
        for name in names {
            let source = URL(fileURLWithPath: fixtures).appendingPathComponent(name)
            let copy = root.appendingPathComponent(name)
            try FileManager.default.copyItem(at: source, to: copy)
            app?.terminate()
            app = launch(opening: copy)
        }
        let launched = try XCTUnwrap(app)
        XCTAssertTrue(launched.textViews[AccessibilityID.replyEditor].waitForExistence(timeout: 20))
        sleep(2)
        saveScreenshot(launched, name: "sample-pages")
    }

    /// html-plan (https://github.com/anthropics/claude-plugins-community の html-plan) の実物のページで、
    /// Respond → Copy response の答えが返信欄に入ることを確かめる。
    func testHTMLPlanResponseFillsTheReply() throws {
        guard let path = ProcessInfo.processInfo.environment["HTML_PLAN_PAGE"] else {
            throw XCTSkip("HTML_PLAN_PAGE が無い (xcodebuild に TEST_RUNNER_HTML_PLAN_PAGE を渡した時だけ実行する)")
        }
        let page = root.appendingPathComponent("plan.html")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: page)
        let app = launch(opening: page)

        let respond = app.webViews.buttons.matching(NSPredicate(format: "title BEGINSWITH %@ OR label BEGINSWITH %@", "Respond", "Respond")).firstMatch
        XCTAssertTrue(respond.waitForExistence(timeout: 30))
        respond.click()
        let copy = app.webViews.buttons["Copy response"]
        XCTAssertTrue(copy.waitForExistence(timeout: 10))
        saveScreenshot(app, name: "html-plan-respond")
        copy.click()

        let editor = app.textViews[AccessibilityID.replyEditor]
        let filled = NSPredicate(format: "value BEGINSWITH %@", "# Re: ")
        wait(for: [expectation(for: filled, evaluatedWith: editor)], timeout: 10)
        saveScreenshot(app, name: "html-plan-reply-filled")
    }
}
