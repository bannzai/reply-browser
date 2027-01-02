import AppKit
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
    /// - Parameters:
    ///   - extra: body の終わりに足す HTML。
    ///   - head: head の終わりに足す HTML。
    private func makePage(title: String, extra: String = "", head: String = "") throws -> URL {
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let html = directory.appendingPathComponent("question.html")
        let source = """
        <!doctype html>
        <html lang="ja"><head><meta charset="utf-8"><title>\(title)</title>\(head)</head>
        <body>
          <h1>\(title)</h1>
          <button onclick="navigator.clipboard.writeText('answer from page').then(() => { document.getElementById('state').textContent = 'copied'; })">Copy response</button>
          <p id="state">not copied</p>
          \(extra)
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

    /// 返信欄で ⌘V を押すと、文のクリップボードは今までどおり文が入り、画像だけのクリップボードは、
    /// 画像がページと同じ場所のファイルになって、そのパスが、選んでいた範囲と入れ替わって返信の文に入る。
    func testAnImagePastedIntoTheReplyIsSavedNextToThePageAndItsPathIsSentInTheReply() throws {
        let page = try makePage(title: "With image")
        let directory = page.deletingLastPathComponent()
        let app = launch(opening: page)
        let editor = app.textViews[AccessibilityID.replyEditor]
        XCTAssertTrue(editor.waitForExistence(timeout: 20))
        editor.click()

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString("see thisX", forType: .string)
        editor.typeKey("v", modifierFlags: .command)
        wait(for: [expectation(for: NSPredicate(format: "value == %@", "see thisX"), evaluatedWith: editor)], timeout: 10)
        // 末尾の「X」を選ぶ。画像のパスはこの選択範囲と入れ替わり、行の途中なので改行してから入る。
        editor.typeKey(.leftArrow, modifierFlags: .shift)

        let png = try XCTUnwrap(try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )).representation(using: .png, properties: [:]))
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        // ⇧⌘V は貼り付けのショートカットではないので、画像を付けない。
        editor.typeKey("v", modifierFlags: [.command, .shift])
        editor.typeKey("v", modifierFlags: .command)

        wait(for: [expectation(for: NSPredicate(format: "value CONTAINS %@", "question.image-"), evaluatedWith: editor)], timeout: 10)
        let images = files(in: directory, containing: ".image-")
        XCTAssertEqual(images.count, 1)
        let image = try XCTUnwrap(images.first)
        XCTAssertEqual(image.pathExtension, "png")
        XCTAssertEqual(try Data(contentsOf: image), png)
        saveScreenshot(app, name: "image-pasted")

        app.buttons[AccessibilityID.sendButton].click()

        waitForReplies(count: 1, directory: directory)
        let reply = try String(contentsOf: try XCTUnwrap(files(in: directory, containing: ".reply-").first), encoding: .utf8)
        let lines = reply.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 3, "文の行・画像のパスの行・末尾の改行: \(reply)")
        XCTAssertEqual(lines[0], "see this")
        XCTAssertEqual(URL(fileURLWithPath: lines[1]).lastPathComponent, image.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: lines[1])), png, "返信の文のパスから、貼った画像を読める")
        XCTAssertEqual(lines[2], "")
    }

    /// 質問した tmux の pane へ移るリンクを押すと、アプリが pane へ移ろうとし、ページは置き換わらない。
    /// 無い pane を指すリンクで確かめる (tmux が無い・動いていない・pane が無いのどれでも、移れなかった理由が画面に出る)。
    func testAPaneLinkIsHandledByTheAppWithoutReplacingThePage() throws {
        let app = launch(opening: try makePage(title: "Asked from a pane", extra: #"<a href="reply-browser://tmux-pane?id=%25999999999">tmux pane link</a>"#))
        let link = app.webViews.links["tmux pane link"]
        XCTAssertTrue(link.waitForExistence(timeout: 20))

        link.click()

        XCTAssertTrue(app.staticTexts["操作に失敗しました"].waitForExistence(timeout: 10), "pane へ移れなかったことが画面に出る")
        saveScreenshot(app, name: "pane-link-failure")
        // アプリの全体から探すと、Touch Bar の中の同じ名前のボタンが先に当たり、押せない (macOS 15 と 26 の runner での実測)。
        app.windows.buttons["OK"].firstMatch.click()
        XCTAssertTrue(app.webViews.buttons["Copy response"].waitForExistence(timeout: 10), "リンクを押してもページは置き換わらない")
    }

    func testATabClosedOutsideTheAppDisappearsWithoutAnyOperationInTheApp() throws {
        let page = try makePage(title: "Closed elsewhere")
        let app = launch(opening: page)
        XCTAssertTrue(app.outlines.staticTexts["Closed elsewhere"].waitForExistence(timeout: 20))

        // 名前の時刻は、タブを開いた時刻より後であればよい (アプリは名前の時刻だけを比べる)。
        try Data().write(to: page.deletingLastPathComponent().appendingPathComponent("question.closed-29991231-000000-000.txt"))

        XCTAssertTrue(app.staticTexts["質問はありません"].waitForExistence(timeout: 10), "ほかの画面が閉じたページのタブが、アプリを操作しなくても一覧から消える")
        XCTAssertEqual(files(in: page.deletingLastPathComponent(), containing: ".closed-").count, 1, "アプリは閉じた印を足さない")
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
        XCTAssertEqual(editor.value as? String, "", "送信すると返信欄が空になる")
        XCTAssertEqual(files(in: directory, containing: ".closed-").count, 0, "送信だけでは閉じた印を作らない")
        XCTAssertTrue(app.outlines.staticTexts["Second question"].exists, "送信の後もタブが一覧に残る")

        app.buttons[AccessibilityID.closeTabButton].click()

        XCTAssertTrue(app.staticTexts["質問はありません"].waitForExistence(timeout: 10))
        XCTAssertEqual(files(in: directory, containing: ".reply-").count, 1)
        XCTAssertEqual(files(in: directory, containing: ".closed-").count, 1)
    }

    /// `open -a <テスト対象のアプリ> <HTML>` を実行し、終わるまで待つ。
    /// - Parameter launchArguments: アプリを起動する時に渡す引数 (`--args` の後ろ)。既定は、agent が質問を送る時と同じ、引数なし。
    private func openWithLaunchServices(page: URL, launchArguments: [String] = []) throws {
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = [
            "-a", Bundle(for: Self.self).bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("ReplyBrowser.app").path,
            page.path,
        ] + (launchArguments.isEmpty ? [] : ["--args"] + launchArguments)
        try open.run()
        open.waitUntilExit()
        XCTAssertEqual(open.terminationStatus, 0)
    }

    /// アプリが起動していない時に `open -a <アプリ> <HTML>` で渡したページは、起動したアプリのウインドウに出る (agent が質問のページを開く時と同じ経路)。
    func testAPageOpenedWhileTheAppIsNotRunningIsShownInAWindow() throws {
        let original = setComesToFrontToggle(isOn: true)
        addTeardownBlock { self.setComesToFrontToggle(isOn: original) }
        let app = XCUIApplication()
        app.terminate()
        try openWithLaunchServices(
            page: makePage(title: "Cold start question"), launchArguments: ["-ReplyBrowserStateDirectory", stateDirectory.path, "-ApplePersistenceIgnoreState", "YES"]
        )
        defer { app.terminate() }

        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30), "open がアプリを起動して前面に出す")
        XCTAssertTrue(app.outlines.staticTexts["Cold start question"].waitForExistence(timeout: 20), "ウインドウのサイドバーにページの題が出る")
        XCTAssertTrue(app.webViews.buttons["Copy response"].waitForExistence(timeout: 20), "ウインドウにページが出る")
    }

    /// 「質問が届いたら前面に出す」をオフにしている時は、起動していないアプリへ `open -a` で渡したページで、起動したアプリが前面に残らない。
    /// ページは一覧に並んでいて、アプリを前面に出すと見える。
    func testWithComingToFrontOffAPageOpenedWhileTheAppIsNotRunningDoesNotStayInFront() throws {
        let original = setComesToFrontToggle(isOn: false)
        addTeardownBlock { self.setComesToFrontToggle(isOn: original) }
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        finder.activate()
        XCTAssertTrue(finder.wait(for: .runningForeground, timeout: 10))
        let app = XCUIApplication()
        try openWithLaunchServices(page: makePage(title: "Quiet cold start"))
        defer { app.terminate() }

        // 起動したアプリが前面に出て後ろへ戻るまでは、実測で長くて 2.7 秒だった。
        // XCUIApplication の state は、テストが起動していないアプリでは .notRunning のままになることがあるため、macOS の一覧で見る
        // (実測: https://github.com/bannzai/reply-browser/actions/runs/53243703688 )。一覧は run loop が回っている間に更新される。
        let bundleIdentifier = "com.github.bannzai.ReplyBrowser"
        RunLoop.current.run(until: Date().addingTimeInterval(8))
        XCTAssertFalse(NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty, "アプリは起動している")
        // アプリが隠れた後に何を前面にするかは macOS が決める。GitHub Actions の macOS 15 では、Finder でなく loginwindow が前面になる機械があり、
        // その機械では 6 回とも loginwindow だった (実測: https://github.com/bannzai/reply-browser/actions/runs/53247559258 )。
        // そのため、前面のアプリの名前ではなく、このアプリが前面に無いことを見る。
        XCTAssertNotEqual(NSWorkspace.shared.frontmostApplication?.bundleIdentifier, bundleIdentifier, "アプリは前面に残らない")

        app.activate()
        let arrived = app.outlines.staticTexts["Quiet cold start"]
        XCTAssertTrue(arrived.waitForExistence(timeout: 20), "前面に出すと、届いたページが一覧にある")

        // `open -a` で起動したアプリは、ページの一覧を利用者の保存先に書くため、届いたページを閉じて一覧から消してから終える。
        arrived.click()
        app.buttons[AccessibilityID.closeTabButton].click()
        XCTAssertTrue(arrived.waitForNonExistence(timeout: 10), "閉じたページは一覧から消える")
    }

    /// 「質問が届いたら前面に出す」をオフにしていても、owner が Finder の「このアプリケーションで開く」で自分で開いたページでは、アプリが前面に出て、
    /// そのまま残る。
    func testWithComingToFrontOffAPageTheOwnerOpensFromFinderBringsTheAppToFront() throws {
        let original = setComesToFrontToggle(isOn: false)
        addTeardownBlock { self.setComesToFrontToggle(isOn: original) }
        let app = launch(opening: nil)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
        try openSampleQuestionFromFinder()

        XCTAssertTrue(app.outlines.staticTexts["通知の既定の時刻をどちらにするか"].waitForExistence(timeout: 20), "ページが一覧に並ぶ")
        // 後ろへ戻る時は、届いてから 0.4 秒以内に戻る (実測: https://github.com/bannzai/reply-browser/actions/runs/53235790824 )。余裕を見て 2 秒待つ。
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.bundleIdentifier, "com.github.bannzai.ReplyBrowser", "アプリは前面に残る")
    }

    /// 「質問が届いたら前面に出す」をオフにしていても、起動していないアプリを owner が Finder の「このアプリケーションで開く」で開いた時は、
    /// 起動したアプリが前面に出て、そのまま残る。
    func testWithComingToFrontOffAPageTheOwnerOpensFromFinderWhileTheAppIsNotRunningBringsTheAppToFront() throws {
        let original = setComesToFrontToggle(isOn: false)
        addTeardownBlock { self.setComesToFrontToggle(isOn: original) }
        try openSampleQuestionFromFinder()
        let app = XCUIApplication()
        defer { app.terminate() }

        // 前面に残らない時は、起動したアプリが後ろへ戻るまで、実測で長くて 2.7 秒だった。余裕を見て 8 秒待つ。
        RunLoop.current.run(until: Date().addingTimeInterval(8))
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.bundleIdentifier, "com.github.bannzai.ReplyBrowser", "アプリは前面に残る")

        app.activate()
        let arrived = app.outlines.staticTexts["通知の既定の時刻をどちらにするか"]
        XCTAssertTrue(arrived.waitForExistence(timeout: 20), "ページが一覧に並ぶ")
        // Finder が起動したアプリは、ページの一覧を利用者の保存先に書くため、届いたページを閉じて一覧から消してから終える。
        arrived.click()
        app.buttons[AccessibilityID.closeTabButton].click()
        XCTAssertTrue(arrived.waitForNonExistence(timeout: 10), "閉じたページは一覧から消える")
    }

    /// 見本の質問のページを、Finder の「このアプリケーションで開く」でこのアプリに渡す。
    private func openSampleQuestionFromFinder() throws {
        // テストが書いたページには隔離の印 (com.apple.quarantine) が付き、macOS 15 ではその確認の所で止まってアプリに届かない
        // (実測: https://github.com/bannzai/reply-browser/actions/runs/53255636488 )。印の付かない、リポジトリに置いた見本のページを使う。
        guard let fixtures = ProcessInfo.processInfo.environment["FIXTURES_DIR"] else {
            throw XCTSkip("FIXTURES_DIR が無い (xcodebuild に TEST_RUNNER_FIXTURES_DIR を渡した時だけ実行する)")
        }
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: fixtures).appendingPathComponent("sample-question.html")])
        XCTAssertTrue(finder.wait(for: .runningForeground, timeout: 10))

        // メニューバーの並びは、アップルメニュー・Finder・ファイルの順。
        finder.menuBars.menuBarItems.element(boundBy: 2).click()
        let openWith = finder.menuItems.matching(NSPredicate(format: "title IN %@", ["Open With", "このアプリケーションで開く"])).firstMatch
        openWith.hover()
        // アップルメニューの「最近使った項目」にも同じ名前の項目があるため、「このアプリケーションで開く」の中から探す。
        let item = openWith.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@", "ReplyBrowser")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10), "このアプリケーションで開く、の一覧にアプリがある")
        item.click()
    }

    /// アプリを起動し、サイドバーの下の「質問が届いたら前面に出す」を isOn にして終了する。既に isOn なら変えない。
    /// - Returns: 変える前の値。
    @discardableResult
    private func setComesToFrontToggle(isOn: Bool) -> Bool {
        let app = launch(opening: nil)
        let toggle = app.switches[AccessibilityID.comesToFrontToggle]
        XCTAssertTrue(toggle.waitForExistence(timeout: 20))
        let original = toggle.value.map { "\($0)" } == "1"
        if original != isOn { toggle.click() }
        XCTAssertEqual(toggle.value.map { "\($0)" }, isOn ? "1" : "0")
        app.terminate()
        return original
    }

    /// 「質問が届いたら前面に出す」をオフにすると、アプリを終了して起動し直してもオフのまま残る。
    func testTheComesToFrontToggleKeepsTheChoiceAfterRelaunch() throws {
        // 設定は利用者の設定のファイルに残るため、オンから始め、途中で失敗しても元の値に戻す。
        let original = setComesToFrontToggle(isOn: true)
        addTeardownBlock { self.setComesToFrontToggle(isOn: original) }
        let first = launch(opening: try makePage(title: "Focus time"))
        let toggle = first.switches[AccessibilityID.comesToFrontToggle]
        XCTAssertTrue(toggle.waitForExistence(timeout: 20))
        XCTAssertEqual(toggle.value.map { "\($0)" }, "1")
        saveScreenshot(first, name: "comes-to-front-on")
        toggle.click()
        XCTAssertEqual(toggle.value.map { "\($0)" }, "0")
        first.terminate()

        let second = launch(opening: nil)
        let kept = second.switches[AccessibilityID.comesToFrontToggle]
        XCTAssertTrue(kept.waitForExistence(timeout: 20))
        XCTAssertEqual(kept.value.map { "\($0)" }, "0")

        saveScreenshot(second, name: "comes-to-front-off")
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
    private func focusPageByCopyingTheAnswer(app: XCUIApplication) {
        let copy = app.webViews.buttons["Copy response"]
        XCTAssertTrue(copy.waitForExistence(timeout: 20))
        copy.click()
        wait(
            for: [expectation(for: NSPredicate(format: "value CONTAINS %@", "answer from page"), evaluatedWith: app.textViews[AccessibilityID.replyEditor])],
            timeout: 10
        )
    }

    /// directory の返信のファイルが count 個になるまで待つ。
    private func waitForReplies(count: Int, directory: URL) {
        wait(
            for: [expectation(for: NSPredicate { _, _ in self.files(in: directory, containing: ".reply-").count == count }, evaluatedWith: nil)],
            timeout: 10
        )
    }

    func testCommandReturnSendsTheReplyAndClosesTheTabWhileTheReplyFieldHasFocus() throws {
        let page = try makePage(title: "Typed answer")
        let app = launch(opening: page)
        let directory = page.deletingLastPathComponent()

        let editor = app.textViews[AccessibilityID.replyEditor]
        XCTAssertTrue(editor.waitForExistence(timeout: 20))
        editor.click()
        editor.typeText("typed reply")
        app.typeKey(.return, modifierFlags: .command)

        XCTAssertTrue(app.staticTexts["質問はありません"].waitForExistence(timeout: 10), "⌘↩ でタブが一覧から消える")
        let replies = files(in: directory, containing: ".reply-")
        XCTAssertEqual(replies.count, 1)
        XCTAssertEqual(try String(contentsOf: try XCTUnwrap(replies.first), encoding: .utf8), "typed reply")
        XCTAssertEqual(files(in: directory, containing: ".closed-").count, 1)
    }

    /// 返信欄が空の時の ⌘↩ は何もしない。後から押した ⇧⌘↩ の送信が終わるまで待つことで、⌘↩ の処理が済んだ後の状態を見る。
    func testCommandReturnWithAnEmptyReplyDoesNothingAndShiftCommandReturnSendsWithoutClosing() throws {
        let page = try makePage(title: "Not answered yet")
        let app = launch(opening: page)
        let directory = page.deletingLastPathComponent()

        let editor = app.textViews[AccessibilityID.replyEditor]
        XCTAssertTrue(editor.waitForExistence(timeout: 20))
        editor.click()
        app.typeKey(.return, modifierFlags: .command)
        editor.typeText("sent and kept open")
        XCTAssertEqual(files(in: directory, containing: ".reply-").count, 0, "空の返信欄の ⌘↩ は返信を書かない")
        app.typeKey(.return, modifierFlags: [.command, .shift])

        waitForReplies(count: 1, directory: directory)
        XCTAssertEqual(try String(contentsOf: try XCTUnwrap(files(in: directory, containing: ".reply-").first), encoding: .utf8), "sent and kept open")
        XCTAssertTrue(app.outlines.staticTexts["Not answered yet"].exists, "空の返信欄の ⌘↩ でも、⇧⌘↩ でも、タブは閉じない")
        XCTAssertEqual(files(in: directory, containing: ".closed-").count, 0)
    }

    /// 返信を受け取らないと表したページでは、返信欄と送信のボタンが無く、送信のキーも効かず、閉じると閉じた印だけが書かれる。
    func testAPageNotAcceptingRepliesCannotBeSentAndClosingWritesOnlyAMarker() throws {
        let page = try makePage(
            title: "Daily report",
            head: #"<script>navigator.clipboard.writeText('copied while loading')</script><meta name="reply-browser-reply" content="none">"#
        )
        let app = launch(opening: page)
        let directory = page.deletingLastPathComponent()

        XCTAssertTrue(app.staticTexts[AccessibilityID.replyNotAccepted].waitForExistence(timeout: 20), "返信を送れない理由が画面に出る")
        XCTAssertFalse(app.outlines.staticTexts["返信待ち"].exists, "サイドバーの行に「返信待ち」を出さない")
        XCTAssertFalse(app.textViews[AccessibilityID.replyEditor].exists)
        XCTAssertFalse(app.buttons[AccessibilityID.sendButton].exists)
        XCTAssertFalse(app.buttons[AccessibilityID.sendAndCloseButton].exists)
        app.webViews.buttons["Copy response"].click()
        XCTAssertTrue(app.webViews.staticTexts["copied"].waitForExistence(timeout: 10))
        app.typeKey(.return, modifierFlags: .command)
        app.typeKey(.return, modifierFlags: [.command, .shift])
        saveScreenshot(app, name: "reply-not-accepted")
        XCTAssertTrue(app.outlines.staticTexts["Daily report"].exists, "送信のキーではタブが閉じない")

        app.buttons[AccessibilityID.closeTabButton].click()

        XCTAssertTrue(app.staticTexts["質問はありません"].waitForExistence(timeout: 10))
        XCTAssertEqual(files(in: directory, containing: ".reply-").count, 0)
        XCTAssertEqual(files(in: directory, containing: ".closed-").count, 1)
    }

    /// 書きかけの返信があるページが、返信を受け取らないページに変わった時は、閉じる前の確認に「送信して閉じる」が出ず、閉じると閉じた印だけが書かれる。
    func testClosingAPageThatStoppedAcceptingRepliesWithADraftOffersNoSending() throws {
        let page = try makePage(title: "Became a report")
        let app = launch(opening: page)
        let directory = page.deletingLastPathComponent()
        let editor = app.textViews[AccessibilityID.replyEditor]
        XCTAssertTrue(editor.waitForExistence(timeout: 20))
        editor.click()
        editor.typeText("draft before the change")
        app.terminate()
        try String(contentsOf: page, encoding: .utf8)
            .replacingOccurrences(of: "</head>", with: #"<meta name="reply-browser-reply" content="none"></head>"#)
            .write(to: page, atomically: true, encoding: .utf8)

        let relaunched = launch(opening: page)
        XCTAssertTrue(relaunched.staticTexts[AccessibilityID.replyNotAccepted].waitForExistence(timeout: 20))
        relaunched.buttons[AccessibilityID.closeTabButton].click()

        let discard = relaunched.sheets.buttons["送信せずに閉じる"]
        XCTAssertTrue(discard.waitForExistence(timeout: 10), "書きかけがあるので、閉じる前に確認する")
        XCTAssertFalse(relaunched.buttons["送信して閉じる"].exists)
        XCTAssertTrue(relaunched.staticTexts["このページは返信を受け取らないため 返信欄に書いた文は送信できません"].exists)
        saveScreenshot(relaunched, name: "close-confirmation-reply-not-accepted")
        discard.click()

        XCTAssertTrue(relaunched.staticTexts["質問はありません"].waitForExistence(timeout: 10))
        XCTAssertEqual(files(in: directory, containing: ".reply-").count, 0)
        XCTAssertEqual(files(in: directory, containing: ".closed-").count, 1)
    }

    /// 書きかけの返信があるページのディレクトリが消えた後でも、「送信せずに閉じる」でタブが閉じ、閉じた印を書けなかったことが警告に出る。
    func testClosingWithoutSendingAfterTheDirectoryIsGoneClosesTheTabAndWarns() throws {
        let page = try makePage(title: "Directory is gone")
        let app = launch(opening: page)
        let editor = app.textViews[AccessibilityID.replyEditor]
        XCTAssertTrue(editor.waitForExistence(timeout: 20))
        editor.click()
        editor.typeText("draft to discard")
        try FileManager.default.removeItem(at: page.deletingLastPathComponent())

        app.buttons[AccessibilityID.closeTabButton].click()
        let discard = app.sheets.buttons["送信せずに閉じる"]
        XCTAssertTrue(discard.waitForExistence(timeout: 10), "書きかけがあるので、閉じる前に確認する")
        discard.click()

        XCTAssertTrue(
            app.sheets.staticTexts
                .matching(NSPredicate(format: "value BEGINSWITH %@", "タブは閉じましたが、閉じた印のファイルを作れませんでした"))
                .firstMatch.waitForExistence(timeout: 10),
            "閉じた印を書けなかったことが警告に出る"
        )
        saveScreenshot(app, name: "closed-without-marker-warning")
        app.sheets.buttons["OK"].click()

        XCTAssertTrue(app.staticTexts["質問はありません"].waitForExistence(timeout: 10), "タブが一覧から消える")
        XCTAssertFalse(app.outlines.staticTexts["Directory is gone"].exists)
    }

    /// 質問のページの中のリンクで、返信を受け取らない別のページへ移っても、質問への返信は書ける。
    func testFollowingALinkToAPageNotAcceptingRepliesKeepsTheReplyField() throws {
        let page = try makePage(title: "Question with a report", extra: #"<a href="report.html">open report</a>"#)
        try Data(#"<!doctype html><html><head><title>Linked report</title><meta name="reply-browser-reply" content="none"></head><body>report</body></html>"#.utf8)
            .write(to: page.deletingLastPathComponent().appendingPathComponent("report.html"))
        let app = launch(opening: page)
        let link = app.webViews.links["open report"]
        XCTAssertTrue(link.waitForExistence(timeout: 20))

        link.click()

        XCTAssertTrue(app.outlines.staticTexts["Linked report"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.staticTexts[AccessibilityID.replyNotAccepted].waitForExistence(timeout: 3))
        XCTAssertTrue(app.textViews[AccessibilityID.replyEditor].exists)
    }

    /// `reply-browser-reply` の値が `none` でないページと、名前が似ているだけの meta のページでは、今までどおり返信欄が出る。
    func testPagesWithSimilarMetaTagsStillAcceptReplies() throws {
        let app = launch(opening: try makePage(
            title: "Similar meta",
            head: #"<meta name="reply-browser-reply" content="text"><meta name="reply-browser" content="none">"#
        ))

        focusPageByCopyingTheAnswer(app: app)

        XCTAssertTrue(app.buttons[AccessibilityID.sendAndCloseButton].isEnabled)
        XCTAssertFalse(app.staticTexts[AccessibilityID.replyNotAccepted].exists)
    }

    func testCommandReturnSendsTheReplyAndClosesTheTabWhileThePageHasFocus() throws {
        let page = try makePage(title: "Answer picked in the page")
        let app = launch(opening: page)
        let directory = page.deletingLastPathComponent()

        focusPageByCopyingTheAnswer(app: app)
        app.typeKey(.return, modifierFlags: .command)

        XCTAssertTrue(app.staticTexts["質問はありません"].waitForExistence(timeout: 10), "⌘↩ でタブが一覧から消える")
        let replies = files(in: directory, containing: ".reply-")
        XCTAssertEqual(replies.count, 1)
        XCTAssertEqual(try String(contentsOf: try XCTUnwrap(replies.first), encoding: .utf8), "answer from page")
        XCTAssertEqual(files(in: directory, containing: ".closed-").count, 1)
    }

    /// 選んでいるタブを、返信欄に出ている書きかけの返信で見分ける (返信欄は選んでいるタブのものだけが出る)。
    private func assertDraftOfSelectedTab(draft: String, app: XCUIApplication, message: String) {
        XCTAssertEqual(
            XCTWaiter.wait(
                for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", draft), object: app.textViews[AccessibilityID.replyEditor])],
                timeout: 10
            ),
            .completed,
            message
        )
    }

    /// title のページを開いて返信欄に draft を書き、アプリを終了する (書きかけの返信は次の起動に残る)。
    private func openPageAndLeaveDraft(title: String, draft: String) throws {
        let app = launch(opening: try makePage(title: title))
        XCTAssertTrue(app.outlines.staticTexts[title].waitForExistence(timeout: 20))
        let editor = app.textViews[AccessibilityID.replyEditor]
        XCTAssertTrue(editor.waitForExistence(timeout: 20))
        editor.click()
        editor.typeText(draft)
        assertDraftOfSelectedTab(draft: draft, app: app, message: "\(title) の返信欄に書きかけの返信が入る")
        app.terminate()
    }

    /// 3 つのページを開いた状態のアプリを返す。タブは開いた順に並び、1 つ目と 2 つ目は返信欄に "first draft"・"second draft" が
    /// 書いてあり、最後に開いた 3 つ目 (返信欄は空) を選んでいる。
    private func launchWithThreeTabs() throws -> XCUIApplication {
        try openPageAndLeaveDraft(title: "First tab", draft: "first draft")
        try openPageAndLeaveDraft(title: "Second tab", draft: "second draft")
        let app = launch(opening: try makePage(title: "Third tab"))
        for title in ["First tab", "Second tab", "Third tab"] {
            XCTAssertTrue(app.outlines.staticTexts[title].waitForExistence(timeout: 20))
        }
        assertDraftOfSelectedTab(draft: "", app: app, message: "最後に開いた 3 つ目のタブを選んでいる")
        return app
    }

    func testShiftCommandBracketsMoveBetweenTabsWhileThePageHasFocus() throws {
        let app = try launchWithThreeTabs()
        focusPageByCopyingTheAnswer(app: app)

        app.typeKey("[", modifierFlags: [.command, .shift])
        assertDraftOfSelectedTab(draft: "second draft", app: app, message: "⇧⌘[ で 1 つ前 (2 つ目) のタブへ移る")

        app.typeKey("]", modifierFlags: [.command, .shift])
        assertDraftOfSelectedTab(draft: "answer from page", app: app, message: "⇧⌘] で 1 つ次 (3 つ目) のタブへ戻る")

        app.typeKey("]", modifierFlags: [.command, .shift])
        assertDraftOfSelectedTab(draft: "first draft", app: app, message: "最後のタブで ⇧⌘] を押すと先頭 (1 つ目) のタブへ回る")
    }

    func testShiftCommandBracketsMoveBetweenTabsWhileTheReplyFieldHasFocus() throws {
        let app = try launchWithThreeTabs()
        let editor = app.textViews[AccessibilityID.replyEditor]
        XCTAssertTrue(editor.waitForExistence(timeout: 20))
        editor.click()
        editor.typeText("third draft")

        app.typeKey("[", modifierFlags: [.command, .shift])
        assertDraftOfSelectedTab(draft: "second draft", app: app, message: "⇧⌘[ で 1 つ前 (2 つ目) のタブへ移る")

        app.typeKey("[", modifierFlags: [.command, .shift])
        assertDraftOfSelectedTab(draft: "first draft", app: app, message: "もう一度 ⇧⌘[ で 1 つ目のタブへ移る")

        app.typeKey("[", modifierFlags: [.command, .shift])
        assertDraftOfSelectedTab(draft: "third draft", app: app, message: "先頭のタブで ⇧⌘[ を押すと最後 (3 つ目) のタブへ回り、書きかけの返信は残る")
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
