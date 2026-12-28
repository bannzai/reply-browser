import AppKit
import SwiftUI
import WebKit

/// 質問ページ 1 つを表示する WKWebView。
struct WebPage: NSViewRepresentable {
    let tab: QuestionTab
    /// 増えるたびにページを読み直す (同じファイルを開き直した時)。
    let reloadCount: Int
    let model: AppModel

    /// ページから受け取るメッセージの名前 (`window.webkit.messageHandlers.<名前>`)。
    static let messageName = "replyBrowser"

    /// ページが返信を受け取るかを知らせるメッセージの名前。中身は、受け取るなら true の真偽値。
    static let replyAcceptedMessageName = "replyBrowserReplyAccepted"

    /// ページを読み込むたびに、返信を受け取るかをアプリへ知らせるスクリプト。
    /// `<meta name="reply-browser-reply" content="none">` があるページだけを、返信を受け取らないページとして扱う (README「ページを作る側へ」)。
    static let replyAcceptedReporter = """
    window.webkit.messageHandlers.\(replyAcceptedMessageName).postMessage(
      document.querySelector('meta[name="reply-browser-reply"][content="none"]') === null
    );
    """

    /// ページがクリップボードへ文を書く呼び出し (`navigator.clipboard.writeText`) を、アプリへの通知に置き換えるスクリプト。
    ///
    /// html-plan の「Copy response」のように、答えをクリップボードへ書くページの答えを返信欄へ入れるために使う。
    /// `file://` のページは WKWebView では安全なコンテキストでなく `navigator.clipboard` が無いことがあるため、
    /// 無い時は代わりのオブジェクトを置く (出典: https://developer.mozilla.org/en-US/docs/Web/API/Clipboard_API の
    /// 「Secure context」)。アプリは受けた文を OS のクリップボードにも書くため、ページの外へ貼ることもできる。
    /// ページの解析中は `replyAcceptedReporter` が見る meta がまだ無いことがあるため、その間に書かれた文は解析が終わってから、
    /// 返信を受け取るかの知らせに続けて、書かれた順に渡す。`writeText` の Promise は渡した後に解決する。
    /// `DOMContentLoaded` は `defer` のスクリプトの読み込みも待つため、解析の終わりは `readystatechange` で受ける
    /// (出典: https://html.spec.whatwg.org/multipage/parsing.html#the-end )。
    static let clipboardHook = """
    (() => {
      const parsed = document.readyState === 'loading'
        ? new Promise((resolve) => document.addEventListener('readystatechange', resolve, { once: true }))
        : Promise.resolve();
      const post = (text) => {
        \(replyAcceptedReporter)
        window.webkit.messageHandlers.\(messageName).postMessage(String(text));
      };
      const writeText = (text) => parsed.then(() => post(text));
      if (navigator.clipboard) {
        navigator.clipboard.writeText = writeText;
      } else {
        Object.defineProperty(navigator, 'clipboard', { value: { writeText }, configurable: true });
      }
    })();
    """

    func makeCoordinator() -> Coordinator {
        Coordinator(tabID: tab.id, model: model, reloadCount: reloadCount)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.clipboardHook, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
        configuration.userContentController.add(context.coordinator, name: Self.messageName)
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.replyAcceptedReporter, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        )
        configuration.userContentController.add(context.coordinator, name: Self.replyAcceptedMessageName)
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        context.coordinator.observeTitle(of: webView)
        webView.loadFileURL(tab.fileURL, allowingReadAccessTo: tab.fileURL.deletingLastPathComponent())
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        if context.coordinator.reloadCount != reloadCount {
            context.coordinator.reloadCount = reloadCount
            Self.reopen(tab.fileURL, in: webView)
        }
    }

    /// 質問のページを読み直す。ページの中のリンクで別のページへ移っていた時は、質問のページへ戻る。
    static func reopen(_ fileURL: URL, in webView: WKWebView) {
        if isPage(webView.url, at: fileURL) {
            webView.reload()
        } else {
            webView.loadFileURL(fileURL, allowingReadAccessTo: fileURL.deletingLastPathComponent())
        }
    }

    /// 表示しているページの URL が、質問のページのファイル (`QuestionTab.fileURL`) を指すか。`#` より後の違いは見ない。タブが閉じていて `fileURL` が無い時は false。
    static func isPage(_ url: URL?, at fileURL: URL?) -> Bool {
        guard let url, url.isFileURL else { return false }
        return url.standardizedFileURL.path == fileURL?.path
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: messageName)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: replyAcceptedMessageName)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        private let tabID: QuestionTab.ID
        private let model: AppModel
        var reloadCount: Int
        /// ページの題の変化の監視。Coordinator が解放されると監視も終わる。
        private var titleObservation: NSKeyValueObservation?

        init(tabID: QuestionTab.ID, model: AppModel, reloadCount: Int) {
            self.tabID = tabID
            self.model = model
            self.reloadCount = reloadCount
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == WebPage.replyAcceptedMessageName {
                // タブの中のリンクで開いた別のページや埋め込みのページの知らせで、返信の書き先のページの値を変えないため。
                guard message.frameInfo.isMainFrame,
                      WebPage.isPage(message.frameInfo.request.url, at: model.tabs.first(where: { $0.id == tabID })?.fileURL),
                      let accepted = message.body as? Bool else { return }
                model.setReplyAccepted(accepted: accepted, tabID: tabID)
                return
            }
            guard let text = message.body as? String else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            model.receiveCopiedText(text, for: tabID)
        }

        /// ページの題 (`<title>`) が決まった時・変わった時に、タブの題へ写す。
        func observeTitle(of webView: WKWebView) {
            titleObservation = webView.observe(\.title, options: [.initial, .new]) { [weak self] webView, _ in
                MainActor.assumeIsolated {
                    guard let self, let title = webView.title else { return }
                    self.model.setTitle(title, for: self.tabID)
                }
            }
        }

        /// ページの中のリンクのうち、Web のページへのリンクは既定のブラウザで開き、tmux の pane へ移るリンクは pane へ移る
        /// (どちらも質問ページを別のページで置き換えないため)。pane へ移れなかった時は、理由を画面のエラーの表示に出す。
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            if let paneID = TmuxPaneJump.paneID(navigationType: navigationAction.navigationType, url: navigationAction.request.url) {
                if let failure = TmuxPaneJump.live.jump(paneID: paneID) {
                    model.errorMessage = failure
                }
                return .cancel
            }
            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url,
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                NSWorkspace.shared.open(url)
                return .cancel
            }
            return .allow
        }
    }
}
