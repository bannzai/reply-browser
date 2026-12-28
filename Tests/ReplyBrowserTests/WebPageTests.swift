@testable import ReplyBrowser
import WebKit
import XCTest

@MainActor
final class WebPageTests: XCTestCase {
    /// ページから届いたメッセージの中身を、届いた順に記録する。
    private final class MessageRecorder: NSObject, WKScriptMessageHandler {
        /// 文のメッセージの中身。返信を受け取るかの知らせ (真偽値) は含めない。
        private(set) var texts: [String] = []

        /// 文のメッセージだけを `texts` の終わりに足す。
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let text = message.body as? String else { return }
            texts.append(text)
        }
    }

    /// condition が true になるまで最大 10 秒待つ。ならなければ message を出してテストを失敗にする。
    private func waitUntil(_ message: String, condition: @MainActor () -> Bool) async throws {
        for _ in 0..<100 where !condition() {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(condition(), message)
    }

    /// 解析中にコピーした文は、解析が終わった直後にコピーした文より先に届き、届いた後に Promise が解決する。
    func testTextCopiedWhileParsingIsDeliveredInOrderBeforeItsPromiseResolves() async throws {
        let recorder = MessageRecorder()
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(
            WKUserScript(source: WebPage.clipboardHook, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
        configuration.userContentController.add(recorder, name: WebPage.messageName)
        configuration.userContentController.add(recorder, name: WebPage.replyAcceptedMessageName)
        let webView = WKWebView(frame: .zero, configuration: configuration)

        webView.loadHTMLString("""
        <!doctype html><script>
        document.addEventListener('DOMContentLoaded', () => navigator.clipboard.writeText('new answer'));
        navigator.clipboard.writeText('old answer')
          .then(() => window.webkit.messageHandlers.\(WebPage.messageName).postMessage('old answer resolved'));
        </script>
        """, baseURL: nil)

        try await waitUntil("3 つのメッセージが届く") { recorder.texts.count >= 3 }
        // 参照が無くなると WKWebView が解放され、読み込みが止まるため。
        withExtendedLifetime(webView) {}
        XCTAssertEqual(recorder.texts, ["old answer", "old answer resolved", "new answer"])
    }

    /// 別のページへ移った後に開き直すと質問のページへ戻り、質問のページを出している時は変わった内容を読み直す。
    func testReopenShowsTheCurrentContentOfTheQuestionPage() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("WebPageTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let question = directory.appendingPathComponent("question.html").standardizedFileURL
        let linked = directory.appendingPathComponent("linked.html")
        try Data("<title>question</title>".utf8).write(to: question)
        try Data("<title>linked</title>".utf8).write(to: linked)
        let webView = WKWebView()
        webView.loadFileURL(linked, allowingReadAccessTo: directory)
        try await waitUntil("リンク先のページが出る") { webView.title == "linked" }

        WebPage.reopen(question, in: webView)
        try await waitUntil("質問のページへ戻る") { webView.title == "question" }

        try Data("<title>changed question</title>".utf8).write(to: question)
        WebPage.reopen(question, in: webView)
        try await waitUntil("変わった内容を読み直す") { webView.title == "changed question" }
    }

    /// 質問のページと同じ path でも、Web のページは質問のページとして扱わない。
    func testOnlyTheFileOfTheQuestionIsTheQuestionPage() throws {
        let question = URL(fileURLWithPath: "/questions/a/question.html")

        XCTAssertTrue(WebPage.isPage(question, at: question))
        XCTAssertTrue(WebPage.isPage(URL(string: "file:///questions/a/question.html#answer"), at: question))
        XCTAssertFalse(WebPage.isPage(URL(string: "https://example.com/questions/a/question.html"), at: question))
        XCTAssertFalse(WebPage.isPage(URL(fileURLWithPath: "/questions/a/report.html"), at: question))
        XCTAssertFalse(WebPage.isPage(nil, at: question))
    }
}
