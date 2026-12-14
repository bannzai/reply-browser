import AppKit
import XCTest
@testable import ReplyBrowser

/// 起動中のアプリに `open -a` でページを開かせた時に、質問のウインドウが画面の前面に出ることを確かめる。
/// このテストはアプリのプロセスの中で動くため、`open -a` の宛先はテストを載せているアプリ自身になる。
/// UI テストで確かめないのは、UI テストのプロセスが App Sandbox の中で動き、そこから実行した `open -a` では
/// ページがアプリに届かなかったため (2026-12-14 の CI の run 49223655174。open は exit 0 で終わったが、ページはサイドバーに並ばなかった)。
@MainActor
final class QuestionWindowTests: XCTestCase {
    /// テストが作るページを置くディレクトリ。
    private var root: URL!

    /// テストが作るページの置き場所を作り、質問のウインドウが画面に出ている状態にする (前のテストがウインドウを最小化した・
    /// 閉じたままで終わっていても、出ている状態から始める)。タブの保存先がテスト用に差し替わっていなければ、テストを始めずに失敗にする
    /// (このテストはアプリのプロセスの中で動くため、差し替わっていないと、開いたタブを利用者の保存先に書く)。
    override func setUpWithError() throws {
        _ = try XCTUnwrap(
            UserDefaults.standard.string(forKey: LaunchOption.stateDirectory).flatMap { $0.hasPrefix("/") ? $0 : nil },
            "タブの保存先がテスト用の絶対パスに差し替わっていない (project.yml の test の commandLineArguments)"
        )
        root = FileManager.default.temporaryDirectory.appendingPathComponent("QuestionWindowTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for window in NSApp.windows where window.canBecomeMain {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
        }
        waitUntil("テストの始まりに、質問のウインドウが画面に出ている") { !self.shownQuestionWindows().isEmpty }
    }

    /// テストが作ったページの置き場所を消す。
    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// 題が title の HTML のページを作り、そのファイルの場所を返す。
    private func makePage(title: String) throws -> URL {
        let html = root.appendingPathComponent("\(UUID().uuidString).html")
        try Data("<!doctype html><html lang=\"ja\"><head><meta charset=\"utf-8\"><title>\(title)</title></head><body><h1>\(title)</h1></body></html>".utf8).write(to: html)
        return html
    }

    /// 画面に出ている質問のウインドウ。最小化したウインドウと閉じたウインドウは含まない。
    private func shownQuestionWindows() -> [NSWindow] {
        NSApp.windows.filter { $0.canBecomeMain && $0.isVisible && !$0.isMiniaturized }
    }

    /// テストが失敗した時に原因を追うための、このアプリのプロセスの数・アプリが前面か・質問のウインドウごとの題と表示の状態。
    private func stateDescription() -> String {
        "このアプリのプロセス \(NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").count) 個、"
            + "前面=\(NSApp.isActive)、"
            + "ウインドウ \(NSApp.windows.filter(\.canBecomeMain).map { "「\($0.title)」visible=\($0.isVisible) miniaturized=\($0.isMiniaturized)" })"
    }

    /// condition が true を返すまで、アプリに届いたイベントを処理しながら timeout 秒まで待つ。返さなければ description とその時の状態を添えてテストを失敗にする。
    // テストはアプリのメインスレッドの上で動き、その間アプリは自分のイベントを処理しない。`open -a` が送るイベントと、ウインドウの最小化・
    // アプリの前面への切り替えは、NSApplication のイベントを取り出して処理するまで反映されない (run loop を回すだけの待ち方では、
    // 2026-12-14 の CI の run 49234422361 で、Finder を前面に出しても NSApp.isActive が変わらず、開いたページも届かなかった)。
    // timeout の既定の 15 秒は、CI の macOS runner でウインドウの最小化のアニメーションとページの読み込みが終わるのを待てる長さ
    // (UI テストの既存の待ち時間 10〜20 秒に合わせた)。
    private func waitUntil(_ description: String, timeout: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.05), inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
        }
        XCTAssertTrue(condition(), "\(description)。\(stateDescription())", file: file, line: line)
    }

    /// `open -a <このアプリ> <HTML>` を実行し、起動中のこのアプリにページを開かせる (agent が質問のページを開く時と同じ経路)。
    private func openWithLaunchServices(_ page: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", Bundle.main.bundlePath, page.path]
        try process.run()
        // open はこのアプリにイベントを送るため、終わるのをイベントを処理しながら待つ。
        waitUntil("open が終わる") { !process.isRunning }
        // Process は、終わっていないプロセスの terminationStatus を読むと例外を投げる。
        guard !process.isRunning else {
            process.terminate()
            return
        }
        XCTAssertEqual(process.terminationStatus, 0, "open が失敗した")
    }

    /// 題が title のページのタブが選ばれた質問のウインドウが画面に出ていて、アプリが前面にあることを確かめる。
    private func assertQuestionWindowIsInFront(showing title: String, file: StaticString = #filePath, line: UInt = #line) {
        waitUntil("質問のウインドウが画面に出ている", file: file, line: line) { !self.shownQuestionWindows().isEmpty }
        waitUntil("アプリが前面になる", file: file, line: line) { NSApp.isActive }
        waitUntil("開いたページのタブが選ばれている (ウインドウの題がページの題になる)", file: file, line: line) {
            self.shownQuestionWindows().contains { $0.title.contains(title) }
        }
    }

    /// ほかのアプリ (Finder) が前面にある時にページを受け取ると、質問のウインドウが前面に出る。
    func testOpeningAPageWhileAnotherAppIsInFrontBringsTheWindowToFront() throws {
        try XCTUnwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first, "Finder が動いている").activate()
        waitUntil("Finder を前面に出すと、アプリは前面でなくなる") { !NSApp.isActive }

        try openWithLaunchServices(makePage(title: "Arrived in background"))

        assertQuestionWindowIsInFront(showing: "Arrived in background")
    }

    /// ウインドウを最小化している時にページを受け取ると、最小化が戻って前面に出る。
    func testOpeningAPageWhileTheWindowIsMinimizedBringsTheWindowBack() throws {
        try XCTUnwrap(shownQuestionWindows().first).miniaturize(nil)
        waitUntil("ウインドウを最小化すると、画面に出ているウインドウが無くなる") { self.shownQuestionWindows().isEmpty }

        try openWithLaunchServices(makePage(title: "Arrived while minimized"))

        assertQuestionWindowIsInFront(showing: "Arrived while minimized")
    }

    /// 既に開いているページをもう一度受け取った時 (タブは増えない) も、最小化したウインドウが戻って前面に出る。
    func testOpeningAnAlreadyOpenPageWhileTheWindowIsMinimizedBringsTheWindowBack() throws {
        let page = try makePage(title: "Arrived twice")
        try openWithLaunchServices(page)
        assertQuestionWindowIsInFront(showing: "Arrived twice")
        try XCTUnwrap(shownQuestionWindows().first).miniaturize(nil)
        waitUntil("ウインドウを最小化すると、画面に出ているウインドウが無くなる") { self.shownQuestionWindows().isEmpty }

        try openWithLaunchServices(page)

        assertQuestionWindowIsInFront(showing: "Arrived twice")
    }

    /// ウインドウを閉じている時 (アプリは終了しない) にページを受け取ると、ウインドウが開き直って前面に出る。
    func testOpeningAPageWithTheWindowClosedShowsAWindowAgain() throws {
        try XCTUnwrap(shownQuestionWindows().first).close()
        waitUntil("ウインドウを閉じると、画面に出ているウインドウが無くなる") { self.shownQuestionWindows().isEmpty }

        try openWithLaunchServices(makePage(title: "Arrived after close"))

        assertQuestionWindowIsInFront(showing: "Arrived after close")
    }
}
