import Foundation

/// 開いている質問ページ 1 つ。サイドバーの 1 行と、ページ・返信欄の 1 組に当たる。
struct QuestionTab: Identifiable, Codable, Equatable {
    let id: UUID
    /// 質問ページの HTML。返信のファイルはこのファイルと同じディレクトリに作る。
    let fileURL: URL
    /// サイドバーに出す題。ページを読み込むまではファイル名、読み込んだ後は HTML の `<title>`。
    var title: String
    /// 返信欄にある、まだ送信していない文。
    var draft: String
    /// ページがクリップボードへ書こうとして返信欄に入った、最後の文。ページが書き直した時に、前の文と入れ替えるために持つ。
    var copiedText: String
}

/// アプリを終了しても質問ページを失わないために、ファイルへ保存する状態。
private struct SavedState: Codable {
    var tabs: [QuestionTab]
    var selection: QuestionTab.ID?
}

/// 開いている質問ページの一覧と、返信の送信・タブを閉じる操作。
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var tabs: [QuestionTab] = []
    @Published var selection: QuestionTab.ID? {
        didSet { save() }
    }
    /// タブごとの、ページを読み直した回数。同じファイルを開き直した時に増やし、表示側が読み直す。
    @Published private(set) var reloadCounts: [QuestionTab.ID: Int] = [:]
    /// 未送信の返信が残ったまま閉じようとしていて、確認を待っているタブ。
    @Published var closeConfirmation: QuestionTab.ID?
    /// タブごとの、いま表示しているページの内容。読み込みが終わるまでは無い。
    @Published private(set) var displayedPages: [QuestionTab.ID: DisplayedPage] = [:]
    /// 承認の署名のために owner の認証を待っているタブ。
    @Published private(set) var signingTab: QuestionTab.ID?
    /// 画面に出す失敗の文 (返信を書けなかった等)。
    @Published var errorMessage: String?

    private let stateFile: URL
    /// 承認の署名を作るもの。
    private let signer: ApprovalSigner
    private let now: () -> Date

    /// - Parameters:
    ///   - stateDirectory: 開いているタブを保存するディレクトリ。
    ///   - signer: 承認の署名を作るもの。
    init(stateDirectory: URL, signer: ApprovalSigner, now: @escaping () -> Date = Date.init) {
        self.stateFile = stateDirectory.appendingPathComponent("tabs.json")
        self.signer = signer
        self.now = now
        restore()
    }

    var selectedTab: QuestionTab? {
        tabs.first { $0.id == selection }
    }

    /// 質問ページを開く。同じファイルのタブが既にあれば、そのタブを選んでページを読み直す (冪等)。
    func open(_ url: URL) {
        let fileURL = url.standardizedFileURL
        if let existing = tabs.first(where: { $0.fileURL == fileURL }) {
            reloadCounts[existing.id, default: 0] += 1
            selection = existing.id
            return
        }
        let tab = QuestionTab(id: UUID(), fileURL: fileURL, title: fileURL.lastPathComponent, draft: "", copiedText: "")
        tabs.append(tab)
        selection = tab.id
        save()
    }

    func setTitle(_ title: String, for id: QuestionTab.ID) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        update(id) { $0.title = trimmed }
    }

    func setDraft(_ draft: String, for id: QuestionTab.ID) {
        update(id) { $0.draft = draft }
    }

    /// ページがクリップボードへ書こうとした文 (html-plan の Copy response 等) を返信欄に入れる。
    func receiveCopiedText(_ text: String, for id: QuestionTab.ID) {
        update(id) { tab in
            tab.draft = Self.draft(afterCopying: text, current: tab.draft, previousCopied: tab.copiedText)
            tab.copiedText = text
        }
    }

    /// ページが書いた文を返信欄に入れた後の、返信欄の文。
    ///
    /// 返信欄が空か、前にページが書いた文のままなら入れ替える。前の文に owner が書き足していれば、前の文の部分だけを
    /// 入れ替える。前の文が残っていなければ、owner の文の後ろに足す (owner が書いた文を消さない)。
    static func draft(afterCopying text: String, current: String, previousCopied: String) -> String {
        if current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }
        if !previousCopied.isEmpty, let range = current.range(of: previousCopied) {
            return current.replacingCharacters(in: range, with: text)
        }
        return current + "\n\n" + text
    }

    /// 表示したページの内容を覚える。読み込み中と、表示とファイルの内容を対応づけられない時は nil を渡す。
    func setDisplayedPage(page: DisplayedPage?, tabID: QuestionTab.ID) {
        displayedPages[tabID] = page
    }

    /// 表示しているページが承認の署名を求めているか。読み込み中で、まだ分からない時は nil。
    func requiresApproval(tabID: QuestionTab.ID) -> Bool? {
        displayedPages[tabID]?.requiresApproval
    }

    func replyCount(for tab: QuestionTab) -> Int {
        ReplyFiles.files(.reply, for: tab.fileURL).count
    }

    /// 返信欄の文を返信のファイルに書き、返信欄を空にする。空の返信欄では何もしない。
    /// - Returns: 返信欄が空か、ファイルに書けた時に true。
    @discardableResult
    func send(_ id: QuestionTab.ID) -> Bool {
        guard let tab = tabs.first(where: { $0.id == id }) else { return false }
        guard !tab.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
        do {
            try ReplyFiles.writeReply(tab.draft, for: tab.fileURL, now: now())
        } catch {
            errorMessage = "返信を書けませんでした: \(error.localizedDescription)"
            return false
        }
        update(id) {
            $0.draft = ""
            $0.copiedText = ""
        }
        return true
    }

    /// 返信欄の文を送信してからタブを閉じる。送信に失敗した時は閉じない (書いた返信を失わないため)。
    func sendAndClose(_ id: QuestionTab.ID) {
        if send(id) {
            close(id)
        }
    }

    /// 返信欄の文を、owner の認証で作った署名を添えて承認として送信し、タブを閉じる。
    ///
    /// 認証されなかった時と、認証を待つ間にタブ・ページ・返信の文のどれかが変わった時は、何も書かず、今の状態を残す。
    func approveAndClose(tabID: QuestionTab.ID) async {
        guard signingTab == nil, let page = displayedPages[tabID], page.requiresApproval,
              let tab = tabs.first(where: { $0.id == tabID }),
              !tab.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        signingTab = tabID
        defer { signingTab = nil }
        do {
            let file = ReplyFiles.unusedReplyFile(html: tab.fileURL, now: now())
            let signature = try await signer.sign(
                statement: ApprovalStatement(pageSHA256: page.sha256, replyFileName: file.lastPathComponent, reply: tab.draft),
                reason: Self.approvalReason(title: tab.title, reply: tab.draft)
            )
            guard displayedPages[tabID] == page, tabs.first(where: { $0.id == tabID })?.draft == tab.draft else {
                errorMessage = "認証の間にページか返信が変わったため、承認として送信していません。もう一度確かめて送信してください"
                return
            }
            try ReplyFiles.writeSignedReply(text: tab.draft, signature: signature, replyFile: file)
        } catch {
            errorMessage = "承認として送信できませんでした: \(error.localizedDescription)"
            return
        }
        close(tabID)
    }

    /// 認証の確認に出す文。どのページのどの返信を承認するかを、確認の画面だけで見分けられるようにする。
    static func approvalReason(title: String, reply: String) -> String {
        // 確認の画面に出せる長さは未確認のため、題は 1 行の要約が入り、返信は 2〜3 文が入る長さに切る。全文は返信欄に見えている。
        "「\(title.prefix(60))」への次の返信を承認として送信: \(reply.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(160))"
    }

    /// タブを閉じてよいかを確かめる。未送信の返信があれば確認を出し、無ければそのまま閉じる。
    func requestClose(_ id: QuestionTab.ID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        if tab.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            close(id)
        } else {
            closeConfirmation = id
        }
    }

    /// タブを閉じ、閉じた印のファイルを作る。未送信の返信は捨てる。
    func close(_ id: QuestionTab.ID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs[index]
        do {
            try ReplyFiles.writeClosedMarker(for: tab.fileURL, now: now())
        } catch {
            errorMessage = "閉じた印のファイルを作れませんでした: \(error.localizedDescription)"
            return
        }
        tabs.remove(at: index)
        reloadCounts[id] = nil
        displayedPages[id] = nil
        if selection == id {
            selection = tabs.indices.contains(index) ? tabs[index].id : tabs.last?.id
        }
        save()
    }

    private func update(_ id: QuestionTab.ID, _ change: (inout QuestionTab) -> Void) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        var tab = tabs[index]
        change(&tab)
        guard tab != tabs[index] else { return }
        tabs[index] = tab
        save()
    }

    private func restore() {
        guard let data = try? Data(contentsOf: stateFile),
              let state = try? JSONDecoder().decode(SavedState.self, from: data) else { return }
        // HTML が消えたページ (作業ディレクトリごと消された等) は表示も返信もできないため、一覧に戻さない。
        tabs = state.tabs.filter { FileManager.default.fileExists(atPath: $0.fileURL.path) }
        selection = tabs.contains { $0.id == state.selection } ? state.selection : tabs.first?.id
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(SavedState(tabs: tabs, selection: selection))
            try data.write(to: stateFile, options: .atomic)
        } catch {
            errorMessage = "開いているタブを保存できませんでした: \(error.localizedDescription)"
        }
    }
}
