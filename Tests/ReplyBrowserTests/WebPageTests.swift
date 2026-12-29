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

    /// `finish` を呼ぶまで、読み込みが終わらないスクリプトを作る。
    private final class UnfinishedLoader: NSObject, WKURLSchemeHandler {
        /// まだ応答していない読み込み。求められるまでと、応答した後と、止められた後は nil。
        private(set) var task: (any WKURLSchemeTask)?

        /// 応答せずに、求められた読み込みを `task` に置く。
        func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
            task = urlSchemeTask
        }

        /// 止められた読み込みに応答すると例外になるため、`task` を消す。
        func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
            task = nil
        }

        /// 待たせていた読み込みに、空のスクリプトを返す。
        func finish() throws {
            let task = try XCTUnwrap(self.task)
            self.task = nil
            task.didReceive(URLResponse(
                url: try XCTUnwrap(task.request.url), mimeType: "text/javascript", expectedContentLength: 0, textEncodingName: "utf-8"
            ))
            task.didFinish()
        }
    }

    /// アプリと同じ組み立てで html を質問ページとして開く。`unfinished:` の読み込みは loader が受ける。
    private func openPage(html: String, loader: UnfinishedLoader) throws -> (model: AppModel, tabID: QuestionTab.ID, webView: WKWebView) {
        try openPage(data: Data(html.utf8), fileName: "question.html", loader: loader)
    }

    /// アプリと同じ組み立てで、中身が data の fileName のファイルを質問ページとして開く。`unfinished:` の読み込みは loader が受ける。
    private func openPage(
        data: Data, fileName: String, loader: UnfinishedLoader
    ) throws -> (model: AppModel, tabID: QuestionTab.ID, webView: WKWebView) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("WebPageTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let question = directory.appendingPathComponent(fileName)
        try data.write(to: question)
        let model = AppModel(stateDirectory: directory.appendingPathComponent("state"))
        model.open(question)
        let tab = try XCTUnwrap(model.tabs.first)
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(loader, forURLScheme: "unfinished")
        let webView = WebPage.makeWebView(
            configuration: configuration,
            coordinator: WebPage.Coordinator(tabID: tab.id, model: model, reloadCount: 0)
        )
        model.beginReplyAcceptanceCheck(tabID: tab.id)
        webView.loadFileURL(tab.fileURL, allowingReadAccessTo: directory)
        return (model, tab.id, webView)
    }

    /// 埋め込みのページが、質問のページの解析中に text をコピーする HTML。解析は loader が応答するまで終わらない。
    private func htmlCopyingInFrameWhileParsing(head: String, text: String) -> String {
        """
        <!doctype html><meta charset="utf-8">\(head)
        <iframe srcdoc="<script>navigator.clipboard.writeText('\(text)')</script>"></iframe>
        <script src="unfinished://host/script.js"></script>
        """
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
            WKUserScript(source: WebPage.pageHook, injectionTime: .atDocumentStart, forMainFrameOnly: false)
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

    /// 解析が外部のスクリプトを待って止まっていても、コピーした文がすぐに届き、Promise が解決する。
    func testCopiedTextIsDeliveredWhileParsingIsBlocked() async throws {
        try await assertTextsDelivered(["answer", "resolved"], html: """
        <!doctype html><script>
        navigator.clipboard.writeText('answer')
          .then(() => window.webkit.messageHandlers.\(WebPage.messageName).postMessage('resolved'));
        </script>
        <script src="unfinished://host/script.js"></script>
        """)
    }

    /// `writeText` に渡した物の中身を後で変えても、呼んだ時点の文が届く。文にできない物では Promise が失敗する。
    func testWriteTextConvertsItsArgumentWhenCalled() async throws {
        try await assertTextsDelivered(["before", "rejected"], html: """
        <!doctype html><script>
        const answer = { value: 'before', toString() { return this.value; } };
        navigator.clipboard.writeText(answer);
        answer.value = 'after';
        navigator.clipboard.writeText({ toString() { throw new Error('no text'); } })
          .catch(() => window.webkit.messageHandlers.\(WebPage.messageName).postMessage('rejected'));
        </script>
        <script src="unfinished://host/script.js"></script>
        """)
    }

    /// `defer` のスクリプトの読み込みが終わらないページでも、コピーした文が届く。
    func testCopiedTextIsDeliveredWhileADeferredScriptIsStillLoading() async throws {
        try await assertTextsDelivered(["answer"], html: """
        <!doctype html><script defer src="unfinished://host/script.js"></script>
        <script>navigator.clipboard.writeText('answer');</script>
        """)
    }

    /// `unfinished:` のスクリプトの読み込みが終わらないうちに、html のページから texts がこの順に届くことを確かめる。
    private func assertTextsDelivered(_ texts: [String], html: String) async throws {
        let recorder = MessageRecorder()
        let loader = UnfinishedLoader()
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(loader, forURLScheme: "unfinished")
        configuration.userContentController.addUserScript(
            WKUserScript(source: WebPage.pageHook, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
        configuration.userContentController.add(recorder, name: WebPage.messageName)
        configuration.userContentController.add(recorder, name: WebPage.replyAcceptedMessageName)
        let webView = WKWebView(frame: .zero, configuration: configuration)

        webView.loadHTMLString(html, baseURL: nil)

        try await waitUntil("メッセージが届き、読み込みが始まる") { recorder.texts.count >= texts.count && loader.task != nil }
        // 参照が無くなると WKWebView が解放され、読み込みが止まるため。
        withExtendedLifetime(webView) {}
        XCTAssertEqual(recorder.texts, texts)
    }

    /// 返信を受け取らないページでは、埋め込みのページが質問のページの解析中にコピーした文も返信欄に入らない。
    func testTextCopiedInAFrameWhileParsingIsNotPutInTheDraftWhenThePageDoesNotAcceptReplies() async throws {
        let loader = UnfinishedLoader()
        let text = "frame-\(UUID().uuidString)"
        let page = try openPage(
            html: htmlCopyingInFrameWhileParsing(head: #"<meta name="reply-browser-reply" content="none">"#, text: text),
            loader: loader
        )

        try await waitUntil("埋め込みのページの文が届く") { NSPasteboard.general.string(forType: .string) == text }
        XCTAssertFalse(page.model.replyNotAcceptedTabIDs.contains(page.tabID), "まだ解析が終わっていない")
        XCTAssertEqual(page.model.tabs.first?.draft, "")

        try loader.finish()
        try await waitUntil("返信を受け取らないページだと分かる") { page.model.replyNotAcceptedTabIDs.contains(page.tabID) }
        withExtendedLifetime(page.webView) {}
        XCTAssertEqual(page.model.tabs.first?.draft, "")
    }

    /// 返信を受け取るページでは、埋め込みのページが質問のページの解析中にコピーした文が、解析が終わった後に返信欄に入る。
    func testTextCopiedInAFrameWhileParsingIsPutInTheDraftAfterParsing() async throws {
        let loader = UnfinishedLoader()
        let text = "frame-\(UUID().uuidString)"
        let page = try openPage(html: htmlCopyingInFrameWhileParsing(head: "", text: text), loader: loader)

        try await waitUntil("埋め込みのページの文が届く") { NSPasteboard.general.string(forType: .string) == text }
        try loader.finish()
        try await waitUntil("返信欄に文が入る") { page.model.tabs.first?.draft == text }
        withExtendedLifetime(page.webView) {}
    }

    /// 解析中に質問のページ、埋め込みのページの順にコピーすると、クリップボードにも返信欄にも後の文が残る。
    func testLaterTextCopiedInAFrameWinsOverEarlierTextOfTheQuestionPage() async throws {
        let loader = UnfinishedLoader()
        let text = "frame-\(UUID().uuidString)"
        let page = try openPage(
            html: htmlCopyingInFrameWhileParsing(head: "<script>navigator.clipboard.writeText('first')</script>", text: text),
            loader: loader
        )

        try await waitUntil("埋め込みのページの文が届く") { NSPasteboard.general.string(forType: .string) == text && loader.task != nil }
        XCTAssertEqual(page.model.tabs.first?.draft, "")
        try loader.finish()
        try await waitUntil("返信欄に文が入る") { page.model.tabs.first?.draft == text }
        withExtendedLifetime(page.webView) {}
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), text)
    }

    /// 返信を受け取るかが分かるまでは、書きかけの返信を送れず、タブも閉じない。受け取らないと分かった後も送れない。
    func testReplyIsNotSentBeforeThePageIsKnownNotToAcceptReplies() async throws {
        let loader = UnfinishedLoader()
        let page = try openPage(html: """
        <!doctype html><meta name="reply-browser-reply" content="none">
        <script src="unfinished://host/script.js"></script>
        """, loader: loader)
        let tab = try XCTUnwrap(page.model.tabs.first)
        page.model.setDraft("書きかけ", for: page.tabID)
        try await waitUntil("解析が止まる") { loader.task != nil }

        page.model.sendAndClose(page.tabID)
        XCTAssertEqual(page.model.tabs.first?.draft, "書きかけ")
        XCTAssertNotNil(page.model.errorMessage)

        try loader.finish()
        try await waitUntil("返信を受け取らないページだと分かる") { page.model.replyNotAcceptedTabIDs.contains(page.tabID) }
        withExtendedLifetime(page.webView) {}
        XCTAssertFalse(page.model.send(page.tabID))
        XCTAssertEqual(page.model.replyCount(for: tab), 0)
    }

    /// 返信を受け取るページでは、解析が終わると書きかけの返信を送れる。
    func testReplyIsSentAfterThePageIsKnownToAcceptReplies() async throws {
        let loader = UnfinishedLoader()
        let page = try openPage(html: "<!doctype html><script src=\"unfinished://host/script.js\"></script>", loader: loader)
        let tab = try XCTUnwrap(page.model.tabs.first)
        page.model.setDraft("書きかけ", for: page.tabID)
        try await waitUntil("解析が止まる") { loader.task != nil }
        XCTAssertFalse(page.model.send(page.tabID))

        try loader.finish()
        try await waitUntil("返信を送れる") { page.model.send(page.tabID) }
        withExtendedLifetime(page.webView) {}
        XCTAssertEqual(page.model.replyCount(for: tab), 1)
    }

    /// 返信を受け取るかが分かる前に、リンク先を読み込めなかった時と質問のページの読み込みが取り消された時は、まだ送れない。
    /// 質問のページを読み込めなかった時は送れる。
    func testOnlyAFailureOfTheQuestionPageAllowsSendingBeforeTheReport() async throws {
        let loader = UnfinishedLoader()
        let page = try openPage(html: "<!doctype html><script src=\"unfinished://host/script.js\"></script>", loader: loader)
        page.model.setDraft("書きかけ", for: page.tabID)
        try await waitUntil("解析が止まる") { loader.task != nil }
        let question = try XCTUnwrap(page.webView.url)
        let navigationDelegate = try XCTUnwrap(page.webView.navigationDelegate)

        navigationDelegate.webView?(page.webView, didFailProvisionalNavigation: nil, withError: URLError(
            .fileDoesNotExist,
            userInfo: [NSURLErrorFailingURLErrorKey: question.deletingLastPathComponent().appendingPathComponent("missing.html")]
        ))
        XCTAssertFalse(page.model.send(page.tabID), "リンク先の失敗")
        navigationDelegate.webView?(page.webView, didFailProvisionalNavigation: nil, withError: URLError(
            .cancelled, userInfo: [NSURLErrorFailingURLErrorKey: question]
        ))
        XCTAssertFalse(page.model.send(page.tabID), "質問のページの取り消し")

        navigationDelegate.webView?(page.webView, didFailProvisionalNavigation: nil, withError: URLError(
            .fileDoesNotExist, userInfo: [NSURLErrorFailingURLErrorKey: question]
        ))
        XCTAssertTrue(page.model.send(page.tabID), "質問のページの失敗")
    }

    /// 返信を受け取るかが分かる前にリンク先へ移ると、リンク先の読み込みが終わっても送れない。
    func testReplyIsNotSentOnALinkedPageOpenedBeforeTheReport() async throws {
        let loader = UnfinishedLoader()
        let page = try openPage(html: """
        <!doctype html><meta name="reply-browser-reply" content="none">
        <script src="unfinished://host/script.js"></script>
        """, loader: loader)
        page.model.setDraft("書きかけ", for: page.tabID)
        try await waitUntil("解析が止まる") { loader.task != nil }
        let directory = try XCTUnwrap(page.webView.url).deletingLastPathComponent()
        let linked = directory.appendingPathComponent("linked.html")
        try Data("<!doctype html><title>linked</title>".utf8).write(to: linked)

        page.webView.loadFileURL(linked, allowingReadAccessTo: directory)
        try await waitUntil("リンク先のページが出る") { page.webView.title == "linked" && !page.webView.isLoading }
        XCTAssertFalse(page.model.send(page.tabID))
    }

    /// HTML でないファイル (PDF) の質問のページでも、読み込みが終わると書きかけの返信を送れる。
    func testReplyIsSentOnAPDFPage() async throws {
        let page = try openPage(
            data: NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 10)).dataWithPDF(inside: NSRect(x: 0, y: 0, width: 10, height: 10)),
            fileName: "question.pdf",
            loader: UnfinishedLoader()
        )
        page.model.setDraft("書きかけ", for: page.tabID)
        XCTAssertFalse(page.model.send(page.tabID))

        try await waitUntil("返信を送れる") { page.model.send(page.tabID) }
        withExtendedLifetime(page.webView) {}
    }

    /// 読み込めないページでも、書きかけの返信を送れる。
    func testReplyIsSentWhenThePageCannotBeLoaded() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("WebPageTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let model = AppModel(stateDirectory: directory.appendingPathComponent("state"))
        model.open(directory.appendingPathComponent("missing.html"))
        let tab = try XCTUnwrap(model.tabs.first)
        model.setDraft("書きかけ", for: tab.id)
        model.beginReplyAcceptanceCheck(tabID: tab.id)
        XCTAssertFalse(model.send(tab.id))
        let webView = WebPage.makeWebView(
            configuration: WKWebViewConfiguration(),
            coordinator: WebPage.Coordinator(tabID: tab.id, model: model, reloadCount: 0)
        )

        webView.loadFileURL(tab.fileURL, allowingReadAccessTo: directory)
        try await waitUntil("返信を送れる") { model.send(tab.id) }
        withExtendedLifetime(webView) {}
        XCTAssertEqual(model.replyCount(for: tab), 1)
    }

    /// 別のページへ移って「戻る」で質問のページへ戻った後も、コピーした文が返信欄に入る。
    func testCopiedTextIsPutInTheDraftAfterGoingBackToTheQuestionPage() async throws {
        let page = try openPage(html: "<!doctype html><title>question</title>", loader: UnfinishedLoader())
        try await waitUntil("質問のページが出る") { page.webView.title == "question" && !page.webView.isLoading }
        let question = try XCTUnwrap(page.webView.url)
        let linked = question.deletingLastPathComponent().appendingPathComponent("linked.html")
        try Data("<!doctype html><title>linked</title>".utf8).write(to: linked)
        page.webView.loadFileURL(linked, allowingReadAccessTo: question.deletingLastPathComponent())
        try await waitUntil("リンク先のページが出る") { page.webView.title == "linked" && !page.webView.isLoading }

        page.webView.goBack()
        try await waitUntil("質問のページへ戻る") { page.webView.title == "question" && !page.webView.isLoading }
        _ = try await page.webView.evaluateJavaScript("navigator.clipboard.writeText('answer'); true")

        try await waitUntil("返信欄に文が入る") { page.model.tabs.first?.draft == "answer" }
    }

    /// `defer` のスクリプトの読み込みが終わらないページでも、返信を受け取らないページだと分かる。
    func testPageThatDoesNotAcceptRepliesIsRecognizedWhileADeferredScriptIsStillLoading() async throws {
        let loader = UnfinishedLoader()
        let page = try openPage(html: """
        <!doctype html><meta name="reply-browser-reply" content="none">
        <script defer src="unfinished://host/script.js"></script>
        """, loader: loader)

        try await waitUntil("返信を受け取らないページだと分かる") { page.model.replyNotAcceptedTabIDs.contains(page.tabID) }
        withExtendedLifetime(page.webView) {}
        XCTAssertNotNil(loader.task, "読み込みが終わっていない")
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

        WebPage.reopen(fileURL: question, webView: webView)
        try await waitUntil("質問のページへ戻る") { webView.title == "question" }

        try Data("<title>changed question</title>".utf8).write(to: question)
        WebPage.reopen(fileURL: question, webView: webView)
        try await waitUntil("変わった内容を読み直す") { webView.title == "changed question" }
    }

    /// 質問のページと同じ path でも、Web のページは質問のページとして扱わない。
    func testOnlyTheFileOfTheQuestionIsTheQuestionPage() throws {
        let question = URL(fileURLWithPath: "/questions/a/question.html")

        XCTAssertTrue(WebPage.isPage(url: question, fileURL: question))
        XCTAssertTrue(WebPage.isPage(url: URL(string: "file:///questions/a/question.html#answer"), fileURL: question))
        XCTAssertFalse(WebPage.isPage(url: URL(string: "https://example.com/questions/a/question.html"), fileURL: question))
        XCTAssertFalse(WebPage.isPage(url: URL(fileURLWithPath: "/questions/a/report.html"), fileURL: question))
        XCTAssertFalse(WebPage.isPage(url: nil, fileURL: question))
    }
}
