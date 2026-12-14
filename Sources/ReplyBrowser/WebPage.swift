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

    /// ページがクリップボードへ文を書く呼び出し (`navigator.clipboard.writeText`) を、アプリへの通知に置き換えるスクリプト。
    ///
    /// html-plan の「Copy response」のように、答えをクリップボードへ書くページの答えを返信欄へ入れるために使う。
    /// `file://` のページは WKWebView では安全なコンテキストでなく `navigator.clipboard` が無いことがあるため、
    /// 無い時は代わりのオブジェクトを置く (出典: https://developer.mozilla.org/en-US/docs/Web/API/Clipboard_API の
    /// 「Secure context」)。アプリは受けた文を OS のクリップボードにも書くため、ページの外へ貼ることもできる。
    static let clipboardHook = """
    (() => {
      const post = (text) => window.webkit.messageHandlers.\(messageName).postMessage(String(text));
      const writeText = (text) => { post(text); return Promise.resolve(); };
      if (navigator.clipboard) {
        navigator.clipboard.writeText = writeText;
      } else {
        Object.defineProperty(navigator, 'clipboard', { value: { writeText }, configurable: true });
      }
    })();
    """

    func makeCoordinator() -> Coordinator {
        Coordinator(tab: tab, model: model, reloadCount: reloadCount)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.clipboardHook, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
        configuration.userContentController.add(context.coordinator, name: Self.messageName)
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        context.coordinator.observeTitle(of: webView)
        webView.loadFileURL(tab.fileURL, allowingReadAccessTo: tab.fileURL.deletingLastPathComponent())
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        if context.coordinator.reloadCount != reloadCount {
            context.coordinator.reloadCount = reloadCount
            webView.reload()
        }
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: messageName)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        private let tabID: QuestionTab.ID
        /// タブが表示する HTML のファイル。
        private let fileURL: URL
        private let model: AppModel
        var reloadCount: Int
        /// ページの題の変化の監視。Coordinator が解放されると監視も終わる。
        private var titleObservation: NSKeyValueObservation?
        /// 読み込みを始めた時のファイルの内容。
        private var loadingHTML: Data?

        init(tab: QuestionTab, model: AppModel, reloadCount: Int) {
            self.tabID = tab.id
            self.fileURL = tab.fileURL
            self.model = model
            self.reloadCount = reloadCount
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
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

        /// 読み込みを始めたページのファイルの内容を控え、前に表示していたページの内容を忘れる。
        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            loadingHTML = try? Data(contentsOf: fileURL)
            model.setDisplayedPage(page: nil, tabID: tabID)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { await rememberDisplayedPage(webView: webView) }
        }

        /// 読み込みの前後でファイルが同じ時だけ、その内容を表示したページとして覚える。違えば読み直す。
        /// 読み込みの途中で書き換えられた時に、owner が見ていない内容に署名しないため。
        func rememberDisplayedPage(webView: WKWebView) async {
            // ページの中の位置への移動で URL に # が付くことがあるため、パスだけを比べる。
            guard let html = loadingHTML, webView.url?.standardizedFileURL.path == fileURL.path,
                  // コメントやスクリプトの中の同じ文字列を数えないよう、文字列ではなく要素として探す。
                  let requiresApproval = try? await webView.evaluateJavaScript(
                      "document.querySelector('meta[name=\"reply-browser-approval\"]') !== null", contentWorld: .defaultClient
                  ) as? Bool,
                  loadingHTML == html else { return }
            guard (try? Data(contentsOf: fileURL)) == html else {
                webView.reload()
                return
            }
            model.setDisplayedPage(
                page: DisplayedPage(sha256: ApprovalStatement.sha256(bytes: html), requiresApproval: requiresApproval), tabID: tabID
            )
        }

        /// ページの中のリンクのうち、Web のページへのリンクは既定のブラウザで開く (質問ページを別のページで置き換えないため)。
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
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
