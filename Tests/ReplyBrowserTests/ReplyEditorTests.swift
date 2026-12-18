import AppKit
import SwiftUI
import XCTest
@testable import ReplyBrowser

/// 返信欄 (`ReplyEditor`) が、欄の文字と返信の文をどう同じに保つかを確かめる。
@MainActor
final class ReplyEditorTests: XCTestCase {
    /// 返信の文の置き場。
    private final class Draft {
        /// 返信の文。
        var text = ""
    }

    /// 返信の文の置き場。
    private var draft: Draft!
    /// 返信欄の NSTextView。
    private var textView: NSTextView!
    /// 確かめる対象。
    private var coordinator: ReplyEditor.Coordinator!

    /// "確定" と書いてある返信欄を作る。
    override func setUp() {
        let draft = Draft()
        self.draft = draft
        textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        coordinator = ReplyEditor.Coordinator(text: Binding(get: { draft.text }, set: { draft.text = $0 }))
        textView.delegate = coordinator
        coordinator.show(text: "", textView: textView)
        textView.insertText("確定", replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// 返信欄の末尾で "みかくてい" を変換している最中にする。
    private func startComposing() {
        textView.setMarkedText("みかくてい", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// 欄に書いた文字は、返信の文になる。
    func testTypedTextIsWrittenToTheDraft() {
        XCTAssertEqual(draft.text, "確定")
    }

    /// 変換している最中の文字は返信の文に入らず、確定した時に入る。
    func testTextBeingComposedIsNotWrittenToTheDraftUntilItIsCommitted() {
        startComposing()
        XCTAssertTrue(textView.hasMarkedText())
        XCTAssertEqual(draft.text, "確定", "変換している最中")

        textView.insertText("未確定", replacementRange: textView.markedRange())

        XCTAssertEqual(draft.text, "確定未確定", "確定した後")
    }

    /// 変換している最中に、変わっていない返信の文を出し直しても (関係のない画面の更新)、確定していない文字が残る。
    func testShowingTheSameDraftWhileComposingKeepsTheTextBeingComposed() {
        startComposing()

        coordinator.show(text: draft.text, textView: textView)

        XCTAssertTrue(textView.hasMarkedText())
        XCTAssertEqual(textView.string, "確定みかくてい")
        XCTAssertEqual(draft.text, "確定")
    }

    /// 変換している最中に返信の文が欄の外で変わると、変換をやめて変わった文が欄に出る。
    func testADraftChangedOutsideTheFieldWhileComposingReplacesTheField() {
        startComposing()
        draft.text = "ページの答え"

        coordinator.show(text: draft.text, textView: textView)

        XCTAssertFalse(textView.hasMarkedText())
        XCTAssertEqual(textView.string, "ページの答え")
        XCTAssertEqual(draft.text, "ページの答え")
    }

    /// 変換している最中の欄の文字と同じ文に返信の文が変わった時も変換をやめ、続けて書いても変わった文が残る。
    func testADraftChangedOutsideTheFieldToTheSameTextAsTheFieldWhileComposingEndsComposing() {
        startComposing()
        draft.text = "確定みかくてい"

        coordinator.show(text: draft.text, textView: textView)

        XCTAssertFalse(textView.hasMarkedText())
        XCTAssertEqual(textView.string, "確定みかくてい")
        textView.insertText("追記", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(draft.text.contains("確定みかくてい"), "欄の外で変わった文が、続けて書いた後も残る。返信の文=\(draft.text)")
    }

    /// 変換している最中に返信の文が空になると (送信)、欄も空になる。
    func testADraftClearedBySendingWhileComposingClearsTheField() {
        startComposing()
        draft.text = ""

        coordinator.show(text: draft.text, textView: textView)

        XCTAssertFalse(textView.hasMarkedText())
        XCTAssertEqual(textView.string, "")
        XCTAssertEqual(draft.text, "")
    }

    /// 変換していない時に返信の文が欄の外で変わると、変わった文が欄に出る。
    func testADraftChangedOutsideTheFieldReplacesTheFieldWhenNotComposing() {
        draft.text = "ページの答え"

        coordinator.show(text: draft.text, textView: textView)

        XCTAssertEqual(textView.string, "ページの答え")
    }

    /// 欄の外で変わった文を出した後に始めた変換も、同じ文の出し直しでは消えない。
    func testAfterADraftChangedOutsideTheFieldIsShownComposingIsProtectedAgain() {
        draft.text = "ページの答え"
        coordinator.show(text: draft.text, textView: textView)
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        startComposing()

        coordinator.show(text: draft.text, textView: textView)

        XCTAssertTrue(textView.hasMarkedText())
        XCTAssertEqual(textView.string, "ページの答えみかくてい")
    }

    /// 変換していない時に、変わっていない返信の文を出し直しても (関係のない画面の更新)、欄を置き換えず、選んでいる範囲が残る。
    func testShowingTheSameDraftWhenNotComposingKeepsTheSelection() {
        textView.setSelectedRange(NSRange(location: 1, length: 0))

        coordinator.show(text: draft.text, textView: textView)

        XCTAssertEqual(textView.selectedRange(), NSRange(location: 1, length: 0))
        XCTAssertEqual(textView.string, "確定")
    }
}
