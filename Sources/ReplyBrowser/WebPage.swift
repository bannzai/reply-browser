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

    /// 返信を受け取るかをアプリへ知らせる文。`pageHook` に埋め込む。
    /// `<meta name="reply-browser-reply" content="none">` があるページだけを、返信を受け取らないページとして扱う (README「ページを作る側へ」)。
    static let replyAcceptedReporter = """
    window.webkit.messageHandlers.\(replyAcceptedMessageName).postMessage(
      document.querySelector('meta[name="reply-browser-reply"][content="none"]') === null
    );
    """

    /// ページを読み込むたびに、返信を受け取るかをアプリへ知らせ、ページがクリップボードへ文を書く呼び出し
    /// (`navigator.clipboard.writeText`) をアプリへの通知に置き換えるスクリプト。
    ///
    /// html-plan の「Copy response」のように、答えをクリップボードへ書くページの答えを返信欄へ入れるために使う。
    /// `file://` のページは WKWebView では安全なコンテキストでなく `navigator.clipboard` が無いことがあるため、
    /// 無い時は代わりのオブジェクトを置く (出典: https://developer.mozilla.org/en-US/docs/Web/API/Clipboard_API の
    /// 「Secure context」)。アプリは受けた文を OS のクリップボードにも書くため、ページの外へ貼ることもできる。
    /// ページの解析中は `replyAcceptedReporter` が見る meta がまだ無いことがあるため、返信を受け取るかは解析が終わってから知らせ、
    /// 書かれた文は解析を待たずに渡す (知らせより先に渡した文は `Coordinator` が返信欄に入れるのを待つ)。
    /// `writeText` は、呼ばれた時点の値を文にして渡し、渡した後に Promise が解決する。文にできない値では Promise が失敗する
    /// (出典: https://webidl.spec.whatwg.org/#es-DOMString )。
    /// 「戻る」で残っていたページが出る時はスクリプトが動き直さないため、`pageshow` でも知らせる
    /// (出典: https://developer.mozilla.org/en-US/docs/Web/API/Window/pageshow_event )。
    /// `DOMContentLoaded` は `defer` のスクリプトの読み込みも待つため、解析の終わりは `readystatechange` で受ける
    /// (出典: https://html.spec.whatwg.org/multipage/parsing.html#the-end )。
    static let pageHook = """
    (() => {
      const parsed = document.readyState === 'loading'
        ? new Promise((resolve) => document.addEventListener('readystatechange', resolve, { once: true }))
        : Promise.resolve();
      const report = () => {
        \(replyAcceptedReporter)
      };
      parsed.then(report);
      window.addEventListener('pageshow', report);
      const writeText = async (text) => {
        window.webkit.messageHandlers.\(messageName).postMessage(`${text}`);
      };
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
        let webView = Self.makeWebView(configuration: WKWebViewConfiguration(), coordinator: context.coordinator)
        model.beginReplyAcceptanceCheck(tabID: tab.id)
        webView.loadFileURL(tab.fileURL, allowingReadAccessTo: tab.fileURL.deletingLastPathComponent())
        return webView
    }

    /// `pageHook` の知らせと画面の移動を coordinator へ渡す WKWebView を作る。ページはまだ読み込まない。configuration には、スクリプトと知らせの受け手を足す。
    static func makeWebView(configuration: WKWebViewConfiguration, coordinator: Coordinator) -> WKWebView {
        configuration.userContentController.addUserScript(
            WKUserScript(source: pageHook, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
        configuration.userContentController.add(coordinator, name: messageName)
        configuration.userContentController.add(coordinator, name: replyAcceptedMessageName)
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = coordinator
        coordinator.observeTitle(of: webView)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        if context.coordinator.reloadCount != reloadCount {
            context.coordinator.reloadCount = reloadCount
            model.beginReplyAcceptanceCheck(tabID: tab.id)
            Self.reopen(fileURL: tab.fileURL, webView: webView)
        }
    }

    /// 質問のページを読み直す。ページの中のリンクで別のページへ移っていた時は、質問のページへ戻る。
    static func reopen(fileURL: URL, webView: WKWebView) {
        if isPage(url: webView.url, fileURL: fileURL) {
            webView.reload()
        } else {
            webView.loadFileURL(fileURL, allowingReadAccessTo: fileURL.deletingLastPathComponent())
        }
    }

    /// 表示しているページの URL が、質問のページのファイル (`QuestionTab.fileURL`) を指すか。`#` より後の違いは見ない。タブが閉じていて `fileURL` が無い時は false。
    static func isPage(url: URL?, fileURL: URL?) -> Bool {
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
        /// 表示しているページから返信を受け取るかの知らせが届いたか、知らせを待つのを終えたか。
        private var isReplyAcceptedReported = false
        /// 返信を受け取るかの知らせより先に、ページや埋め込みのページから届いた文。届いた順に並ぶ。
        private var textsBeforeReport: [String] = []
        /// ページの題の変化の監視。Coordinator が解放されると監視も終わる。
        private var titleObservation: NSKeyValueObservation?

        init(tabID: QuestionTab.ID, model: AppModel, reloadCount: Int) {
            self.tabID = tabID
            self.model = model
            self.reloadCount = reloadCount
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == WebPage.replyAcceptedMessageName {
                guard message.frameInfo.isMainFrame, let accepted = message.body as? Bool else { return }
                // タブの中のリンクで開いた別のページの知らせで、返信の書き先のページの値を変えないため。
                if isQuestionPage(url: message.frameInfo.request.url) {
                    model.setReplyAccepted(accepted: accepted, tabID: tabID)
                }
                endReplyAcceptanceCheck(pageURL: message.frameInfo.request.url)
                return
            }
            guard let text = message.body as? String else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            if isReplyAcceptedReported {
                model.receiveCopiedText(text, for: tabID)
            } else {
                textsBeforeReport.append(text)
            }
        }

        /// 別のページか読み直したページに替わった時に、前のページの知らせと、返信欄に入れる前の文を捨てる。
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            isReplyAcceptedReported = false
            textsBeforeReport = []
            if isQuestionPage(url: webView.url) {
                model.beginReplyAcceptanceCheck(tabID: tabID)
            }
        }

        /// 読み込みが終わっても知らせが無いページ (スクリプトが動かない形式のファイル) で、返信を送れないままにしない。
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            endReplyAcceptanceCheck(pageURL: webView.url)
        }

        /// 途中で読み込めなくなったページで、返信を送れないままにしない。
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            endReplyAcceptanceCheck(error: error, pageURL: webView.url)
        }

        /// 質問のページが読み込めない (ファイルが無い等) 時に、返信を送れないままにしない。リンク先を読み込めなかった時は、質問のページが出たままなので何もしない。
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            let failingURL = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL
            if isQuestionPage(url: failingURL) {
                endReplyAcceptanceCheck(error: error, pageURL: failingURL)
            }
        }

        /// pageURL のページの読み込みの失敗で、返信を受け取るかを待つのを終える。別の読み込みに替わって取り消された時は、替わった読み込みの結果を待つ。
        private func endReplyAcceptanceCheck(error: any Error, pageURL: URL?) {
            if (error as? URLError)?.code != .cancelled {
                endReplyAcceptanceCheck(pageURL: pageURL)
            }
        }

        /// pageURL のページの知らせを待つのを終え、待たせていた文を届いた順に返信欄へ渡す。
        /// 質問のページが返信を受け取るかはリンク先のページでは決まらないため、送信できるようにするのは pageURL が質問のページの時だけ。
        private func endReplyAcceptanceCheck(pageURL: URL?) {
            isReplyAcceptedReported = true
            if isQuestionPage(url: pageURL) {
                model.endReplyAcceptanceCheck(tabID: tabID)
            }
            textsBeforeReport.forEach { model.receiveCopiedText($0, for: tabID) }
            textsBeforeReport = []
        }

        /// url が、このタブの質問のページのファイルを指すか。
        private func isQuestionPage(url: URL?) -> Bool {
            WebPage.isPage(url: url, fileURL: model.tabs.first(where: { $0.id == tabID })?.fileURL)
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
