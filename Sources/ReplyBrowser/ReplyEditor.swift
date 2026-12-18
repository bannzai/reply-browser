import AppKit
import SwiftUI

/// 返信の文を書く欄。
///
/// 日本語を変換している最中 (確定していない文字がある時) は、`text` が欄の外で変わった時 (送信・ページの答えの取り込み) を除いて、
/// 欄の文字を `text` で置き換えない。
/// SwiftUI の `TextEditor` は、変換している最中に画面が更新されると、確定していない文字を含まない `text` で欄を置き換え、
/// 確定していない文字が消える (bannzai/castle#4516。別のページが届いてタブの一覧が変わった時に起きた。
/// 再現: https://github.com/bannzai/reply-browser/actions/runs/50235938082 )。
struct ReplyEditor: NSViewRepresentable {
    /// 欄に出す文。確定した文字だけが書き戻される。
    @Binding var text: String

    /// 欄の文字の変化を `text` へ書き戻す Coordinator を作る。
    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    /// 縦にスクロールする NSTextView を作り、`text` を入れて返す。
    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.drawsBackground = false
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        textView.setAccessibilityIdentifier(AccessibilityID.replyEditor)
        context.coordinator.show(text: text, textView: textView)
        return scrollView
    }

    /// 画面が更新された時に、`text` を欄に出す (`Coordinator.show`)。
    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.text = $text
        guard let textView = scrollView.documentView as? NSTextView else { return }
        context.coordinator.show(text: text, textView: textView)
    }

    /// 欄と `text` を同じ文に保つ。欄の文字が変わった時は確定した文字を `text` へ書き戻し、`text` が変わった時は欄に出す。
    final class Coordinator: NSObject, NSTextViewDelegate {
        /// 書き戻す先。
        var text: Binding<String>
        /// 欄と `text` が最後に同じだった時の文。変換している最中に `text` がこの文から変わっていれば、欄の外で変わっている。
        private var synced = ""
        /// `show` が欄の文字を置き換えている最中か。その間に欄が出す変化の通知は、確定した文字として書き戻さない。
        private var isShowing = false

        /// text を書き戻す先にして作る。
        init(text: Binding<String>) {
            self.text = text
        }

        /// text を textView に出す。変換している最中で、text が欄の外で変わっていない時は、確定していない文字を残すため何もしない。
        /// 変換している最中に text が欄の外で変わっていた時は、変換をやめて text を出す (確定していない文字は消える)。
        func show(text: String, textView: NSTextView) {
            guard textView.string != text, !(textView.hasMarkedText() && text == synced) else { return }
            synced = text
            isShowing = true
            textView.inputContext?.discardMarkedText()
            textView.unmarkText()
            textView.string = text
            isShowing = false
        }

        /// 欄の文字が変わった通知を受け、変換している最中でも `show` の置き換えの最中でもなければ、欄の文を `text` へ書く。
        func textDidChange(_ notification: Notification) {
            guard !isShowing, let textView = notification.object as? NSTextView, !textView.hasMarkedText() else { return }
            synced = textView.string
            text.wrappedValue = textView.string
        }
    }
}
