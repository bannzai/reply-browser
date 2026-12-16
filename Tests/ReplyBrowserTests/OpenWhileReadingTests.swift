import AppKit
import XCTest
@testable import ReplyBrowser

/// 起動中のアプリに `open -a` でページを開かせた時に、どのタブが選ばれるかを確かめる (agent が質問のページを開く時と同じ経路)。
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
    /// 終わっていても、出ている状態から始める)。タブの保存先がテスト用に差し替わっていなければ、テストを始めずに失敗にする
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
        let window = try XCTUnwrap(pageWindow(), "質問のウインドウがある")
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        waitUntil("テストの始まりに、質問のウインドウが画面に出ている") { self.pageWindowIsShown() }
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
    // 最小化したウインドウは canBecomeMain が false を返すため、最小化できるウインドウであることで見分ける
    // (開くダイアログ等のパネルと、文字入力の候補を出すシステムのウインドウは最小化できない)。
    private func pageWindow() -> NSWindow? {
        NSApp.windows.first { !($0 is NSPanel) && $0.styleMask.contains(.miniaturizable) }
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

    /// `open -a <このアプリ> <HTML>` を実行し、起動中のこのアプリにページを開かせて、ページのタブが一覧に並ぶまで待つ。
    private func openWithLaunchServices(_ page: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", Bundle.main.bundlePath, page.path]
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
}
