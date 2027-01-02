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
    /// タブを開いた時刻 (`ReplyFiles.timestamp` の形)。これより後の時刻の閉じた印があるページは、アプリの外で閉じられたものとして扱う。
    /// この値を持たない版が保存した状態から読んだ時は空で、`AppModel` が読み込んだ時刻で埋める。
    var openedAt: String
}

extension QuestionTab {
    /// `openedAt` を持たない版が保存した状態も読む。extension に置くのは、自動で作られる全プロパティの init を残すため。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        fileURL = try container.decode(URL.self, forKey: .fileURL)
        title = try container.decode(String.self, forKey: .title)
        draft = try container.decode(String.self, forKey: .draft)
        copiedText = try container.decode(String.self, forKey: .copiedText)
        // 空は「開いた時刻が分からない」の印。どの時刻の閉じた印とも比べられない値にして、前の回の閉じた印で外さない。
        openedAt = try container.decodeIfPresent(String.self, forKey: .openedAt) ?? ""
    }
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
    /// 返信を受け取らないと表しているページのタブ。ページの HTML が正なので `tabs.json` には保存せず、ページを読み込むたびに決め直す。
    @Published private(set) var replyNotAcceptedTabIDs: Set<QuestionTab.ID> = []
    /// ページを読み込み始めてから、返信を受け取るかがまだ分かっていないタブ。`replyNotAcceptedTabIDs` は、分かるまで前に読み込んだ時の値のまま残る。
    private var replyAcceptancePendingTabIDs: Set<QuestionTab.ID> = []
    /// 未送信の返信が残ったまま閉じようとしていて、確認を待っているタブ。
    @Published var closeConfirmation: QuestionTab.ID?
    /// 画面に出す失敗の文 (返信を書けなかった等)。
    @Published var errorMessage: String?

    private let stateFile: URL
    private let now: () -> Date
    /// `syncWithFiles` が最後に数えた、タブごとの返信の数。アプリの外で返信が書かれたことを表示へ伝えるために比べる。
    private var syncedReplyCounts: [QuestionTab.ID: Int] = [:]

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
        // アプリの外で閉じられたページを開き直した時に、残っているタブを読み直すのではなく、新しいタブとして開くため。
        syncWithFiles()
        let fileURL = url.standardizedFileURL
        let opened: QuestionTab.ID
        if let existing = tabs.first(where: { $0.fileURL == fileURL }) {
            reloadCounts[existing.id, default: 0] += 1
            opened = existing.id
        } else {
            let tab = QuestionTab(
                id: UUID(), fileURL: fileURL, title: fileURL.lastPathComponent, draft: "", copiedText: "",
                openedAt: ReplyFiles.timestamp(now())
            )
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

    /// ページを読み込み始めたタブを、返信を受け取るかが分かるまで送信できない状態にする。開いていないタブでは何もしない。
    func beginReplyAcceptanceCheck(tabID: QuestionTab.ID) {
        guard tabs.contains(where: { $0.id == tabID }) else { return }
        replyAcceptancePendingTabIDs.insert(tabID)
    }

    /// 返信を受け取るかを待つのを終える。ページから知らせが無かった時は、前の値 (無ければ、受け取る) のまま送信できるようになる。
    func endReplyAcceptanceCheck(tabID: QuestionTab.ID) {
        replyAcceptancePendingTabIDs.remove(tabID)
    }

    /// 読み込んだページが返信を受け取るか (`accepted`) を、タブに写す。開いていないタブでは何もしない。
    func setReplyAccepted(accepted: Bool, tabID: QuestionTab.ID) {
        guard tabs.contains(where: { $0.id == tabID }), replyNotAcceptedTabIDs.contains(tabID) == accepted else { return }
        if accepted {
            replyNotAcceptedTabIDs.remove(tabID)
        } else {
            replyNotAcceptedTabIDs.insert(tabID)
        }
    }

    /// ページがクリップボードへ書こうとした文 (html-plan の Copy response 等) を返信欄に入れる。返信を受け取らないページの文は入れない。
    func receiveCopiedText(_ text: String, for id: QuestionTab.ID) {
        guard !replyNotAcceptedTabIDs.contains(id) else { return }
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

    /// 返信欄に貼られた画像 (PNG) を、ページと同じ場所のファイルに書き、書いたファイルを返す。agent は、返信の文に入ったパスからこの画像を読む。
    /// ほかの画面で閉じられたページと、書けなかった時は nil を返し、付けられなかったことを `errorMessage` に出す。
    func attachImage(png: Data, tabID: QuestionTab.ID) -> URL? {
        syncWithFiles()
        guard let tab = tabs.first(where: { $0.id == tabID }) else {
            errorMessage = "このページはほかの画面で閉じられたため、画像を付けられませんでした"
            return nil
        }
        do {
            return try ReplyFiles.writeImage(png: png, html: tab.fileURL, now: now())
        } catch {
            errorMessage = "画像を書けませんでした: \(error.localizedDescription)"
            return nil
        }
    }

    /// 貼った画像のファイルのパスを返信欄に入れる時の文。
    ///
    /// パスを 1 行に 1 つにする (agent が返信の文からパスを取り出せるようにするため)。カーソルより前の文 `preceding` が
    /// 行の途中で終わっていれば改行してから入れ、パスの後ろも改行する。
    static func attachmentText(path: String, after preceding: String) -> String {
        (preceding.isEmpty || preceding.hasSuffix("\n") ? "" : "\n") + path + "\n"
    }

    func replyCount(for tab: QuestionTab) -> Int {
        ReplyFiles.files(.reply, for: tab.fileURL).count
    }

    /// 返信欄の文を返信のファイルに書き、返信欄を空にする。空の返信欄では何もしない。
    /// ほかの画面で閉じられたページには書かず、送れなかったことを `errorMessage` に出す (閉じた印より後の返信を agent は読まないため)。
    /// 返信を受け取らないページと、受け取るかがまだ分からないページにも書かず、同じように `errorMessage` に出す。
    /// - Returns: 返信欄が空か、ファイルに書けた時に true。
    @discardableResult
    func send(_ id: QuestionTab.ID) -> Bool {
        syncWithFiles()
        guard let tab = tabs.first(where: { $0.id == id }) else {
            errorMessage = "このページはほかの画面で閉じられたため、返信を送れませんでした"
            return false
        }
        guard !replyNotAcceptedTabIDs.contains(id) else {
            errorMessage = "このページは返信を受け取らないため、返信を送れませんでした"
            return false
        }
        guard !tab.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
        guard !replyAcceptancePendingTabIDs.contains(id) else {
            errorMessage = "ページの読み込みが終わっていないため、返信を送れませんでした。読み込みが終わってから送ってください"
            return false
        }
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

    /// タブを閉じ、閉じた印のファイルを作る。未送信の返信は捨てる。ほかの画面で閉じられたページには、閉じた印を足さない。
    /// 閉じた印を書けない時 (ページのディレクトリが消えた等) もタブは閉じ、書けなかったことを `errorMessage` で知らせる。
    func close(_ id: QuestionTab.ID) {
        syncWithFiles()
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs[index]
        do {
            try ReplyFiles.writeClosedMarker(for: tab.fileURL, now: now())
        } catch {
            errorMessage = "タブは閉じましたが、閉じた印のファイルを作れませんでした。質問した側には閉じたことが伝わりません: \(error.localizedDescription)"
        }
        removeTab(index: index)
    }

    /// アプリの外 (同じファイルの決まりで返信と閉じた印を書く、ほかの画面) で起きたことを、開いているタブへ写す。
    /// タブを開いた後の閉じた印があるページのタブを、閉じた印を足さずに一覧から外し、返信の数が変わっていれば表示を更新させる。
    func syncWithFiles() {
        for tab in tabs where ReplyFiles.isClosed(html: tab.fileURL, openedAt: tab.openedAt) {
            guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { continue }
            removeTab(index: index)
        }
        let replyCounts = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, replyCount(for: $0)) })
        if replyCounts != syncedReplyCounts {
            syncedReplyCounts = replyCounts
            objectWillChange.send()
        }
    }

    /// タブを一覧から外し、選んでいたタブなら隣のタブを選ぶ。そのタブを閉じる確認を出していれば取り下げる。
    private func removeTab(index: Int) {
        let id = tabs[index].id
        tabs.remove(at: index)
        reloadCounts[id] = nil
        replyNotAcceptedTabIDs.remove(id)
        replyAcceptancePendingTabIDs.remove(id)
        if closeConfirmation == id {
            closeConfirmation = nil
        }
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
        let restoredAt = ReplyFiles.timestamp(now())
        tabs = state.tabs.filter { FileManager.default.fileExists(atPath: $0.fileURL.path) }.map { tab in
            guard tab.openedAt.isEmpty else { return tab }
            var tab = tab
            tab.openedAt = restoredAt
            return tab
        }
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
