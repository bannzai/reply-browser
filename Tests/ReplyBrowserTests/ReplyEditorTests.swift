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

    func testTypedTextIsWrittenToTheDraft() {
        XCTAssertEqual(draft.text, "確定")
    }

    func testTextBeingComposedIsNotWrittenToTheDraftUntilItIsCommitted() {
        startComposing()
        XCTAssertTrue(textView.hasMarkedText())
        XCTAssertEqual(draft.text, "確定", "変換している最中")

        textView.insertText("未確定", replacementRange: textView.markedRange())

        XCTAssertEqual(draft.text, "確定未確定", "確定した後")
    }

    func testShowingTheSameDraftWhileComposingKeepsTheTextBeingComposed() {
        startComposing()

        coordinator.show(text: draft.text, textView: textView)

        XCTAssertTrue(textView.hasMarkedText())
        XCTAssertEqual(textView.string, "確定みかくてい")
        XCTAssertEqual(draft.text, "確定")
    }

    func testADraftChangedOutsideTheFieldWhileComposingReplacesTheField() {
        startComposing()
        draft.text = "ページの答え"

        coordinator.show(text: draft.text, textView: textView)

        XCTAssertFalse(textView.hasMarkedText())
        XCTAssertEqual(textView.string, "ページの答え")
        XCTAssertEqual(draft.text, "ページの答え")
    }

    func testADraftChangedOutsideTheFieldToTheSameTextAsTheFieldWhileComposingEndsComposing() {
        startComposing()
        draft.text = "確定みかくてい"

        coordinator.show(text: draft.text, textView: textView)

        XCTAssertFalse(textView.hasMarkedText())
        XCTAssertEqual(textView.string, "確定みかくてい")
        textView.insertText("追記", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(draft.text.contains("確定みかくてい"), "欄の外で変わった文が、続けて書いた後も残る。返信の文=\(draft.text)")
    }

    func testADraftClearedBySendingWhileComposingClearsTheField() {
        startComposing()
        draft.text = ""

        coordinator.show(text: draft.text, textView: textView)

        XCTAssertFalse(textView.hasMarkedText())
        XCTAssertEqual(textView.string, "")
        XCTAssertEqual(draft.text, "")
    }

    func testADraftChangedOutsideTheFieldReplacesTheFieldWhenNotComposing() {
        draft.text = "ページの答え"

        coordinator.show(text: draft.text, textView: textView)

        XCTAssertEqual(textView.string, "ページの答え")
    }

    func testAfterADraftChangedOutsideTheFieldIsShownComposingIsProtectedAgain() {
        draft.text = "ページの答え"
        coordinator.show(text: draft.text, textView: textView)
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        startComposing()

        coordinator.show(text: draft.text, textView: textView)

        XCTAssertTrue(textView.hasMarkedText())
        XCTAssertEqual(textView.string, "ページの答えみかくてい")
    }
}
