import AppKit
import XCTest
@testable import ReplyBrowser

/// 起動中のアプリに `open -a` でページを開かせた時に、どのタブが選ばれるかと、返信欄に入力している文字が残るかを確かめる (agent が質問のページを開く時と同じ経路)。
/// このテストはアプリのプロセスの中で動くため、`open -a` の宛先はテストを載せているアプリ自身になる。
/// 選ばれているタブは、アプリが保存したタブの一覧のファイルから読む。
@MainActor
final class OpenWhileReadingTests: XCTestCase {
    /// アプリが保存するタブの一覧のうち、このテストが読む部分。
    private struct SavedTabs: Decodable {
        /// 開いているページのタブ。
        let tabs: [QuestionTab]
        /// 選ばれているタブ。
        let selection: QuestionTab.ID?

        /// 選ばれているタブのページのファイル名。
        var selectedFileName: String? {
            tabs.first { $0.id == selection }?.fileURL.lastPathComponent
        }
    }

    /// テストが作るページを置くディレクトリ。
    private var root: URL!
    /// アプリがタブの一覧を保存するディレクトリ。
    private var stateDirectory: URL!

    /// テストが作るページの置き場所を作り、質問のウインドウが画面に出ている状態にする (前のテストがウインドウを最小化したままで
    /// 終わっていても、出ている状態から始める)。「質問が届いたら前面に出す」はオンにする。タブの保存先がテスト用に差し替わっていなければ、テストを始めずに失敗にする
    /// (このテストはアプリのプロセスの中で動くため、差し替わっていないと、開いたタブを利用者の保存先に書く)。
    override func setUpWithError() throws {
        stateDirectory = URL(
            fileURLWithPath: try XCTUnwrap(
                UserDefaults.standard.string(forKey: LaunchOption.stateDirectory).flatMap { $0.hasPrefix("/") ? $0 : nil },
                "タブの保存先がテスト用の絶対パスに差し替わっていない (project.yml の test の commandLineArguments)"
            ),
            isDirectory: true
        )
        root = FileManager.default.temporaryDirectory.appendingPathComponent("OpenWhileReadingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        setComesToFrontOnArrival(isOn: true)
        let window = try XCTUnwrap(pageWindow(), "質問のウインドウがある")
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        waitUntil("テストの始まりに、質問のウインドウが画面に出ている") { self.pageWindowIsShown() }
    }

    /// テストの間だけ、「質問が届いたら前面に出す」の設定を isOn にする。nil なら、owner が一度も選んでいない状態にする。利用者の設定のファイルには書かない
    /// (起動時の引数と同じ、プロセスの中だけにある領域に置く。この領域は設定のファイルより先に読まれる)。
    private func setComesToFrontOnArrival(isOn: Bool?) {
        var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments[Preference.comesToFrontOnArrival] = isOn
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }

    /// テストが作ったページの置き場所を消す。
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// HTML のページを作り、そのファイルの場所を返す。
    private func makePage() throws -> URL {
        let html = root.appendingPathComponent("\(UUID().uuidString).html")
        try Data("<!doctype html><html lang=\"ja\"><head><meta charset=\"utf-8\"><title>Question</title></head><body><h1>Question</h1></body></html>".utf8).write(to: html)
        return html
    }

    /// 質問のウインドウが画面に出ているか。最小化したウインドウと閉じたウインドウは数えない。
    private func pageWindowIsShown() -> Bool {
        pageWindow().map { $0.isVisible && !$0.isMiniaturized } ?? false
    }

    /// 質問のウインドウ。最小化している時・閉じている時も返す。
    private func pageWindow() -> NSWindow? {
        NSApp.windows.first(where: AppDelegate.isPageWindow)
    }

    /// 質問のウインドウに出ている返信欄。ページを選んでいない時は nil。
    private func replyEditor() -> NSTextView? {
        /// view とその下の view のうち、最初に見つかった、書き込める NSTextView を返す。無ければ nil。
        func find(view: NSView) -> NSTextView? {
            if let textView = view as? NSTextView, textView.isEditable {
                return textView
            }
            for subview in view.subviews {
                if let found = find(view: subview) {
                    return found
                }
            }
            return nil
        }
        return pageWindow()?.contentView.flatMap { find(view: $0) }
    }

    /// メニュー「質問」の title の項目を選ぶ (owner が ⇧⌘[・⇧⌘] でタブを移る時と同じ処理が動く)。
    private func chooseQuestionMenuItem(title: String) throws {
        let menu = try XCTUnwrap(NSApp.mainMenu?.items.first { $0.title == "質問" }?.submenu, "メニュー「質問」がある")
        let index = menu.indexOfItem(withTitle: title)
        XCTAssertGreaterThanOrEqual(index, 0, "メニュー「質問」に「\(title)」がある")
        menu.performActionForItem(at: index)
    }

    /// page のタブの返信欄の文として、アプリが保存した文。
    private func savedDraft(page: URL) -> String? {
        savedTabs()?.tabs.first { $0.fileURL.lastPathComponent == page.lastPathComponent }?.draft
    }

    /// アプリが保存したタブの一覧。まだ保存されていなければ nil。
    private func savedTabs() -> SavedTabs? {
        guard let data = try? Data(contentsOf: stateDirectory.appendingPathComponent("tabs.json")) else { return nil }
        return try? JSONDecoder().decode(SavedTabs.self, from: data)
    }

    /// テストが失敗した時に原因を追うための、アプリが前面か・質問のウインドウが出ているか・保存されたタブの一覧。
    private func stateDescription() -> String {
        let saved = savedTabs()
        return "前面=\(NSApp.isActive)、ウインドウが出ている=\(pageWindowIsShown())、"
            + "タブ=\(saved?.tabs.map(\.fileURL.lastPathComponent) ?? [])、選ばれているタブ=\(saved?.selectedFileName ?? "なし")"
    }

    /// condition が true を返すまで、アプリに届いたイベントを処理しながら timeout 秒まで待つ。返さなければ description とその時の状態を添えてテストを失敗にする。
    // テストはアプリのメインスレッドの上で動き、その間アプリは自分のイベントを処理しない。`open -a` が送るイベントと、ウインドウの最小化・
    // アプリの前面への切り替えは、NSApplication のイベントを取り出して処理するまで反映されない。
    private func waitUntil(_ description: String, timeout: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.05), inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
        }
        XCTAssertTrue(condition(), "\(description)。\(stateDescription())", file: file, line: line)
    }

    /// seconds 秒の間、アプリに届いたイベントを処理し続ける。「変わらないまま」を、遅れて起きる変化を見逃さずに確かめるために使う。
    private func watchForChanges(seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        waitUntil("\(seconds) 秒が経つ") { Date() > end }
    }

    /// `open -a <このアプリ> <HTML>` を実行し、起動中のこのアプリにページを開かせて、ページのタブが一覧に並ぶまで待つ。
    /// - Parameter inBackground: true なら `-g` を付け、macOS にアプリを前面にさせない。既定は、agent が質問を送る時と同じ、`-g` なし。
    private func openWithLaunchServices(_ page: URL, inBackground: Bool = false, file: StaticString = #filePath, line: UInt = #line) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = (inBackground ? ["-g"] : []) + ["-a", Bundle.main.bundlePath, page.path]
        try process.run()
        waitUntil("開いたページのタブが一覧に並ぶ", file: file, line: line) {
            self.savedTabs()?.tabs.contains { $0.fileURL.lastPathComponent == page.lastPathComponent } ?? false
        }
        waitUntil("open が終わる", file: file, line: line) { !process.isRunning }
    }

    /// ほかのアプリ (Finder) を前面にして、このアプリが前面でない状態にする。
    private func bringAnotherAppToFront() throws {
        try XCTUnwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first, "Finder が動いている").activate()
        waitUntil("Finder を前面に出すと、アプリは前面でなくなる") { !NSApp.isActive }
    }

    /// ほかのアプリを使っている時に届いたページを開き、そのページを owner が読んでいる最中 (アプリが前面になってから
    /// `AppDelegate.arrivalGrace` 秒より長く経ち、ウインドウが出ている) の状態にする。開いたページを返す。
    private func startReadingAPage() throws -> URL {
        try bringAnotherAppToFront()
        let reading = try makePage()
        try openWithLaunchServices(reading)
        waitUntil("ほかのアプリを使っている時に届いたページのタブが選ばれる") { self.savedTabs()?.selectedFileName == reading.lastPathComponent }
        waitUntil("ページを受け取ったアプリが前面になる") { NSApp.isActive }
        let readingSince = Date()
        waitUntil("前面になってから、読んでいる最中とみなす秒数が経つ") { Date().timeIntervalSince(readingSince) > AppDelegate.arrivalGrace }
        return reading
    }

    /// ほかのアプリ (Finder) が前面にある時に届いたページは、そのタブが選ばれ、アプリが前面になる。
    func testAPageThatArrivesWhileAnotherAppIsInFrontIsSelected() throws {
        try bringAnotherAppToFront()
        let earlier = try makePage()
        try openWithLaunchServices(earlier)
        waitUntil("先に届いたページのタブが選ばれる") { self.savedTabs()?.selectedFileName == earlier.lastPathComponent }
        try bringAnotherAppToFront()

        let arrived = try makePage()
        try openWithLaunchServices(arrived)

        waitUntil("後から届いたページのタブが選ばれる") { self.savedTabs()?.selectedFileName == arrived.lastPathComponent }
        waitUntil("アプリが前面になる") { NSApp.isActive }
    }

    /// owner がページを読んでいる最中に届いたページは、一覧に並ぶだけで、選ばれているタブは読んでいるページのまま変わらない。
    func testAPageThatArrivesWhileThePageIsBeingReadDoesNotReplaceIt() throws {
        let reading = try startReadingAPage()

        try openWithLaunchServices(makePage())

        XCTAssertEqual(savedTabs()?.selectedFileName, reading.lastPathComponent, stateDescription())
        XCTAssertTrue(NSApp.isActive, stateDescription())
    }

    /// アプリが前面にあっても、ウインドウを最小化している時に届いたページは、そのタブが選ばれる (読んでいるページが画面に無いため)。
    func testAPageThatArrivesWhileTheWindowIsMinimizedIsSelected() throws {
        _ = try startReadingAPage()
        try XCTUnwrap(pageWindow()).miniaturize(nil)
        waitUntil("ウインドウを最小化すると、画面に出ているウインドウが無くなる") { !self.pageWindowIsShown() }

        let arrived = try makePage()
        try openWithLaunchServices(arrived)

        waitUntil("最小化している時に届いたページのタブが選ばれる") { self.savedTabs()?.selectedFileName == arrived.lastPathComponent }
        waitUntil("最小化していたウインドウが画面に戻る") { self.pageWindowIsShown() }
    }

    /// owner がページを読んでいる最中に届いたページは、ウインドウを閉じ直さない (閉じて出し直すと、画面が一度消えてから現れる)。
    func testAPageThatArrivesWhileThePageIsBeingReadDoesNotCloseAndReshowTheWindow() throws {
        _ = try startReadingAPage()
        let window = try XCTUnwrap(pageWindow())
        var changes: [String] = []
        let observers = [NSWindow.willCloseNotification, NSWindow.didResignKeyNotification, NSWindow.didResignMainNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { changes.append($0.name.rawValue) }
        }
        defer { observers.forEach(NotificationCenter.default.removeObserver) }

        try openWithLaunchServices(makePage())
        let arrivedAt = Date()
        waitUntil("ページが届いてから 1 秒、ウインドウの動きを見る") { Date().timeIntervalSince(arrivedAt) > 1 }

        XCTAssertEqual(changes, [], stateDescription())
        XCTAssertTrue(window.isVisible && window.isKeyWindow, stateDescription())
    }

    /// ウインドウを閉じている時に届いたページは、そのタブが選ばれ、ウインドウが画面に出る。
    func testAPageThatArrivesWhileTheWindowIsClosedIsSelectedAndShowsTheWindow() throws {
        _ = try startReadingAPage()
        try XCTUnwrap(pageWindow()).performClose(nil)
        waitUntil("ウインドウを閉じると、画面に出ているウインドウが無くなる") { !self.pageWindowIsShown() }

        let arrived = try makePage()
        try openWithLaunchServices(arrived)

        waitUntil("閉じている時に届いたページのタブが選ばれる") { self.savedTabs()?.selectedFileName == arrived.lastPathComponent }
        waitUntil("閉じていたウインドウが画面に出る") { self.pageWindowIsShown() }
    }

    /// 前面に出さない設定で、ほかのアプリを使っている時に `open -a` でページが届くと、タブは一覧に並んで選ばれるが、
    /// 前に使っていたアプリが前面に戻り、そのまま変わらない。
    func testWithComingToFrontOffTheAppGoesBackBehindTheAppInUse() throws {
        setComesToFrontOnArrival(isOn: false)
        try bringAnotherAppToFront()

        let arrived = try makePage()
        try openWithLaunchServices(arrived)

        waitUntil("アプリが前面でなくなる") { !NSApp.isActive }
        watchForChanges(seconds: 1)
        XCTAssertFalse(NSApp.isActive, stateDescription())
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.bundleIdentifier, "com.apple.finder", "前に使っていたアプリが前面にある")
        XCTAssertEqual(savedTabs()?.selectedFileName, arrived.lastPathComponent, stateDescription())
        XCTAssertTrue(pageWindowIsShown(), "出ていたウインドウは、消えずに後ろに残る")
    }

    /// 前面に出さない設定では、ページが、アプリが前面になるより先に届いた時も、アプリは前に使っていたアプリの後ろへ戻る。
    func testWithComingToFrontOffTheAppGoesBackWhenThePageArrivesBeforeTheActivation() throws {
        setComesToFrontOnArrival(isOn: false)
        try bringAnotherAppToFront()
        var activationCount = 0
        let observer = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in activationCount += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }

        // `open -a` ではこの順になる回を選べないため、ページの受け取りと前面化を、この順で直接起こす。
        try XCTUnwrap(NSApp.delegate).application?(NSApp, open: [makePage()])
        NSApp.activate(ignoringOtherApps: true)
        waitUntil("アプリが一度前面になる") { activationCount > 0 }
        watchForChanges(seconds: 1)

        XCTAssertFalse(NSApp.isActive, stateDescription())
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.bundleIdentifier, "com.apple.finder", "前に使っていたアプリが前面にある")
    }

    /// 前面に出さない設定では、アプリが既に前面にあり、その知らせだけが遅れている間にページが続けて 2 件届いた時も、知らせが届くと、
    /// アプリは前に使っていたアプリの後ろへ戻る (起動していないアプリに `open -a` でページが渡された時の順)。
    func testWithComingToFrontOffTheAppGoesBackWhenTheActivationNoticeComesLongAfterThePages() throws {
        setComesToFrontOnArrival(isOn: false)
        try bringAnotherAppToFront()
        NSApp.activate(ignoringOtherApps: true)
        waitUntil("アプリが前面になる") { NSApp.isActive }
        let delegate = try XCTUnwrap(NSApp.delegate)
        // 起動した直後と同じ、前面になった知らせをまだ受けていない状態にする。
        delegate.applicationDidResignActive?(Notification(name: NSApplication.didResignActiveNotification))

        try delegate.application?(NSApp, open: [makePage()])
        try delegate.application?(NSApp, open: [makePage()])
        watchForChanges(seconds: AppDelegate.activationDelayLimit + 0.2)
        XCTAssertTrue(NSApp.isActive, "知らせを受けるまでは動かない。\(stateDescription())")
        delegate.applicationDidBecomeActive?(Notification(name: NSApplication.didBecomeActiveNotification))

        waitUntil("アプリが後ろへ戻る") { !NSApp.isActive }
        watchForChanges(seconds: 1)
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.bundleIdentifier, "com.apple.finder", "前に使っていたアプリが前面にある")
    }

    /// 前面に出さない設定で、届いたページと一緒に前面になったアプリを後ろへ戻した直後に、owner がアプリを前面に出すと、そのまま前面に残る。
    func testWithComingToFrontOffTheOwnerCanBringTheAppToFrontRightAfterItWentBack() throws {
        setComesToFrontOnArrival(isOn: false)
        try bringAnotherAppToFront()
        NSApp.activate(ignoringOtherApps: true)
        waitUntil("アプリが前面になる") { NSApp.isActive }
        try XCTUnwrap(NSApp.delegate).application?(NSApp, open: [makePage()])
        waitUntil("アプリが後ろへ戻る") { !NSApp.isActive }

        NSApp.activate(ignoringOtherApps: true)
        watchForChanges(seconds: 1)

        XCTAssertTrue(NSApp.isActive, stateDescription())
    }

    /// 設定を一度も選んでいない時は、オンの時と同じく、届いたページで、最小化したウインドウが画面に戻る。
    // `-g` で渡すのは、`open` がアプリを前面に出す動きを混ぜずに、アプリがウインドウを戻すことだけを見るため。
    func testWithoutAChoiceAnArrivedPageRestoresAMinimizedWindow() throws {
        try XCTSkipIf(
            UserDefaults.standard.persistentDomain(forName: XCTUnwrap(Bundle.main.bundleIdentifier))?[Preference.comesToFrontOnArrival] != nil,
            "この Mac の利用者が設定を選んでいるため、選んでいない状態を作れない"
        )
        setComesToFrontOnArrival(isOn: nil)
        try XCTUnwrap(pageWindow()).miniaturize(nil)
        waitUntil("ウインドウを最小化すると、画面に出ているウインドウが無くなる") { !self.pageWindowIsShown() }
        try bringAnotherAppToFront()

        try openWithLaunchServices(makePage(), inBackground: true)

        waitUntil("ウインドウが画面に戻る") { self.pageWindowIsShown() }
    }

    /// 前面に出さない設定で `open -g -a` でページが届くと、アプリは一瞬も前面にならない。
    func testWithComingToFrontOffAPageOpenedInTheBackgroundNeverActivatesTheApp() throws {
        setComesToFrontOnArrival(isOn: false)
        try bringAnotherAppToFront()
        var activationCount = 0
        let observer = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in activationCount += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }

        try openWithLaunchServices(makePage(), inBackground: true)
        watchForChanges(seconds: 1)

        XCTAssertEqual(activationCount, 0, stateDescription())
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.bundleIdentifier, "com.apple.finder")
    }

    /// 前面に出さない設定で `open -g -a` でページが届いた後に、owner がアプリを前面に出すと、そのまま前面に残る。
    func testWithComingToFrontOffTheOwnerCanBringTheAppToFrontAfterAPageOpenedInTheBackground() throws {
        setComesToFrontOnArrival(isOn: false)
        try bringAnotherAppToFront()
        try openWithLaunchServices(makePage(), inBackground: true)
        watchForChanges(seconds: AppDelegate.activationDelayLimit + 0.5)

        NSApp.activate(ignoringOtherApps: true)
        watchForChanges(seconds: 1)

        XCTAssertTrue(NSApp.isActive, stateDescription())
    }

    /// 前面に出さない設定で、前面になった知らせが遅れている間にページが届き、知らせを受ける前にアプリが前面でなくなった後に、owner が
    /// アプリを前面に出すと、そのまま前面に残る。
    func testWithComingToFrontOffTheOwnerCanBringTheAppToFrontAfterTheActivationNoticeNeverCame() throws {
        setComesToFrontOnArrival(isOn: false)
        try bringAnotherAppToFront()
        NSApp.activate(ignoringOtherApps: true)
        waitUntil("アプリが前面になる") { NSApp.isActive }
        let delegate = try XCTUnwrap(NSApp.delegate)
        // 起動した直後と同じ、前面になった知らせをまだ受けていない状態にする。
        delegate.applicationDidResignActive?(Notification(name: NSApplication.didResignActiveNotification))
        try delegate.application?(NSApp, open: [makePage()])
        try bringAnotherAppToFront()
        watchForChanges(seconds: AppDelegate.activationDelayLimit + 0.5)

        NSApp.activate(ignoringOtherApps: true)
        watchForChanges(seconds: 1)

        XCTAssertTrue(NSApp.isActive, stateDescription())
    }

    /// 前面に出さない設定では、最小化しているウインドウは、ページが届いた後も最小化したままになる。
    func testWithComingToFrontOffAMinimizedWindowStaysMinimized() throws {
        setComesToFrontOnArrival(isOn: false)
        try XCTUnwrap(pageWindow()).miniaturize(nil)
        waitUntil("ウインドウを最小化すると、画面に出ているウインドウが無くなる") { !self.pageWindowIsShown() }
        try bringAnotherAppToFront()

        try openWithLaunchServices(makePage())
        watchForChanges(seconds: 2)

        XCTAssertEqual(pageWindow()?.isMiniaturized, true, stateDescription())
        XCTAssertFalse(NSApp.isActive, stateDescription())
    }

    /// 前面に出さない設定では、アプリが前面のままウインドウだけを最小化している時も、ページが届いた後に最小化したままになる。
    func testWithComingToFrontOffAWindowMinimizedInTheFrontAppStaysMinimized() throws {
        _ = try startReadingAPage()
        setComesToFrontOnArrival(isOn: false)
        try XCTUnwrap(pageWindow()).miniaturize(nil)
        waitUntil("ウインドウを最小化すると、画面に出ているウインドウが無くなる") { !self.pageWindowIsShown() }

        try openWithLaunchServices(makePage())
        watchForChanges(seconds: 2)

        XCTAssertEqual(pageWindow()?.isMiniaturized, true, stateDescription())
    }

    /// 前面に出さない設定では、閉じているウインドウは、ページが届いた後も閉じたままになる。
    func testWithComingToFrontOffAClosedWindowStaysClosed() throws {
        setComesToFrontOnArrival(isOn: false)
        try XCTUnwrap(pageWindow()).performClose(nil)
        waitUntil("ウインドウを閉じると、画面に出ているウインドウが無くなる") { !self.pageWindowIsShown() }
        try bringAnotherAppToFront()

        try openWithLaunchServices(makePage())
        watchForChanges(seconds: 2)

        XCTAssertFalse(pageWindowIsShown(), stateDescription())
        XCTAssertFalse(NSApp.isActive, stateDescription())
    }

    /// 前面に出さない設定でも、owner がページを読んでいる最中に届いたページで、アプリが後ろへ下がらない。
    func testWithComingToFrontOffTheAppBeingReadStaysInFront() throws {
        let reading = try startReadingAPage()
        setComesToFrontOnArrival(isOn: false)

        try openWithLaunchServices(makePage())
        watchForChanges(seconds: 1)

        XCTAssertTrue(NSApp.isActive, stateDescription())
        XCTAssertTrue(pageWindowIsShown(), stateDescription())
        XCTAssertEqual(savedTabs()?.selectedFileName, reading.lastPathComponent, stateDescription())
    }

    /// 返信欄で日本語を変換している最中 (確定していない文字がある時) にページが届いても、確定していない文字は消えず、
    /// 続けて確定した文字が返信欄の文になる。
    func testTextBeingComposedInTheReplyFieldSurvivesAPageArrival() throws {
        let reading = try startReadingAPage()
        waitUntil("読んでいるページの返信欄が出る") { self.replyEditor() != nil }
        let editor = try XCTUnwrap(replyEditor())
        XCTAssertTrue(try XCTUnwrap(pageWindow()).makeFirstResponder(editor), stateDescription())
        editor.insertText("確定", replacementRange: NSRange(location: NSNotFound, length: 0))
        waitUntil("確定した文字が保存される") { self.savedDraft(page: reading) == "確定" }
        let committedAt = Date()
        waitUntil("確定してから 0.5 秒、画面の更新が終わるのを待つ") { Date().timeIntervalSince(committedAt) > 0.5 }
        editor.setMarkedText("みかくてい", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        let composingSince = Date()
        waitUntil("変換を始めてから 0.5 秒、画面の更新を待つ") { Date().timeIntervalSince(composingSince) > 0.5 }
        XCTAssertTrue(editor.hasMarkedText(), "ページが届く前は、変換している最中のまま。返信欄=\(editor.string)")
        XCTAssertEqual(editor.string, "確定みかくてい", "ページが届く前の返信欄")
        XCTAssertEqual(savedDraft(page: reading), "確定", "確定していない文字は、返信欄の文として保存されない")

        try openWithLaunchServices(makePage())
        let arrivedAt = Date()
        waitUntil("ページが届いてから 1 秒、返信欄の動きを見る") { Date().timeIntervalSince(arrivedAt) > 1 }

        XCTAssertEqual(savedTabs()?.selectedFileName, reading.lastPathComponent, stateDescription())
        XCTAssertTrue(replyEditor() === editor, "返信欄が作り直されていない")
        let firstResponder = pageWindow()?.firstResponder
        XCTAssertTrue(firstResponder === editor, "入力の宛先が返信欄のまま。宛先=\(String(describing: firstResponder))")
        XCTAssertTrue(editor.hasMarkedText(), "ページが届いた後も、変換している最中のまま。返信欄=\(editor.string)")
        XCTAssertEqual(editor.string, "確定みかくてい", "ページが届いた後の返信欄")
        XCTAssertEqual(savedDraft(page: reading), "確定", "ページが届いた時に保存された返信欄の文に、確定していない文字は入らない")
        editor.insertText("未確定", replacementRange: editor.markedRange())
        waitUntil("確定した文字が、読んでいるページの返信欄の文として保存される") { self.savedDraft(page: reading) == "確定未確定" }
        XCTAssertEqual(savedDraft(page: reading), "確定未確定", "保存された返信欄の文")
    }

    /// 返信欄で日本語を変換している最中に別のタブへ移ると、移った先のタブの返信欄が出て、前のタブで変換していた文字は混ざらない。
    /// 前のタブへ戻ると、確定していた文字が返信欄に出る。
    func testMovingToAnotherTabWhileComposingShowsTheReplyFieldOfThatTab() throws {
        let reading = try startReadingAPage()
        waitUntil("読んでいるページの返信欄が出る") { self.replyEditor() != nil }
        let editor = try XCTUnwrap(replyEditor())
        XCTAssertTrue(try XCTUnwrap(pageWindow()).makeFirstResponder(editor), stateDescription())
        editor.insertText("確定", replacementRange: NSRange(location: NSNotFound, length: 0))
        let other = try makePage()
        try openWithLaunchServices(other)
        waitUntil("確定した文字が保存される") { self.savedDraft(page: reading) == "確定" }
        let arrivedAt = Date()
        waitUntil("ページが届いてから 0.5 秒、画面の更新が終わるのを待つ") { Date().timeIntervalSince(arrivedAt) > 0.5 }
        XCTAssertEqual(savedTabs()?.selectedFileName, reading.lastPathComponent, stateDescription())
        editor.setMarkedText("みかくてい", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(editor.hasMarkedText(), "タブを移る前は、変換している最中。返信欄=\(editor.string)")

        try chooseQuestionMenuItem(title: "次の質問")

        waitUntil("届いたページのタブへ移る") { self.savedTabs()?.selectedFileName == other.lastPathComponent }
        waitUntil("移った先のタブの返信欄は空") { self.replyEditor().map { $0 !== editor && $0.string.isEmpty } ?? false }
        XCTAssertEqual(savedDraft(page: other), "", "移った先のタブの返信欄の文として、前のタブの文字は保存されない")

        try chooseQuestionMenuItem(title: "前の質問")

        waitUntil("読んでいたページのタブへ戻る") { self.savedTabs()?.selectedFileName == reading.lastPathComponent }
        waitUntil("戻ったタブの返信欄に、確定していた文字が出る") { self.replyEditor()?.string.hasPrefix("確定") ?? false }
        XCTAssertEqual(savedDraft(page: other), "", "戻った後も、移った先のタブの返信欄の文は空")
    }
}
