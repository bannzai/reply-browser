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
    /// 画面に出す失敗の文 (返信を書けなかった等)。
    @Published var errorMessage: String?

    private let stateFile: URL
    private let now: () -> Date

    /// - Parameter stateDirectory: 開いているタブを保存するディレクトリ。
    init(stateDirectory: URL, now: @escaping () -> Date = Date.init) {
        self.stateFile = stateDirectory.appendingPathComponent("tabs.json")
        self.now = now
        restore()
    }

    var selectedTab: QuestionTab? {
        tabs.first { $0.id == selection }
    }

    /// 質問ページを開く。同じファイルのタブが既にあれば、タブを増やさずにそのページを読み直す (冪等)。
    /// - Parameter keepingSelection: false なら開いたページのタブを選ぶ。true なら選んでいるタブを変えず、開いたページは一覧に並ぶだけにする
    ///   (owner が読んでいるページを、後から届いたページで差し替えないため)。選んでいるタブが無い時は、true でも開いたページのタブを選ぶ。
    func open(_ url: URL, keepingSelection: Bool = false) {
        let fileURL = url.standardizedFileURL
        let opened: QuestionTab.ID
        if let existing = tabs.first(where: { $0.fileURL == fileURL }) {
            reloadCounts[existing.id, default: 0] += 1
            opened = existing.id
        } else {
            let tab = QuestionTab(id: UUID(), fileURL: fileURL, title: fileURL.lastPathComponent, draft: "", copiedText: "")
            tabs.append(tab)
            opened = tab.id
        }
        if !keepingSelection || selectedTab == nil {
            selection = opened
        }
        save()
    }

    /// 一覧で、選んでいるタブから offset 個先 (負なら前) のタブを選ぶ。端を越えたら反対の端へ回る。
    /// タブが無ければ何もせず、どのタブも選んでいなければ先頭のタブを選ぶ。
    func selectTab(offsetBy offset: Int) {
        guard !tabs.isEmpty else { return }
        guard let index = tabs.firstIndex(where: { $0.id == selection }) else {
            selection = tabs[0].id
            return
        }
        selection = tabs[((index + offset) % tabs.count + tabs.count) % tabs.count].id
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
