import AppKit
import SwiftUI

/// 返信の文を書く欄。
///
/// 日本語を変換している最中 (確定していない文字がある時) は、欄の文字を `text` で置き換えない。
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
        textView.string = text
        textView.setAccessibilityIdentifier(AccessibilityID.replyEditor)
        return scrollView
    }

    /// 変換している最中でなく、欄の文が `text` と違う時だけ、欄の文を `text` で置き換える。
    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.text = $text
        guard let textView = scrollView.documentView as? NSTextView, !textView.hasMarkedText(), textView.string != text else { return }
        textView.string = text
    }

    /// 欄の文字が変わった時に、確定した文字を `text` へ書き戻す。
    final class Coordinator: NSObject, NSTextViewDelegate {
        /// 書き戻す先。
        var text: Binding<String>

        /// text を書き戻す先にして作る。
        init(text: Binding<String>) {
            self.text = text
        }

        /// 欄の文字が変わった通知を受け、変換している最中でなければ欄の文を `text` へ書く。
        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView, !textView.hasMarkedText() else { return }
            text.wrappedValue = textView.string
        }
    }
}
