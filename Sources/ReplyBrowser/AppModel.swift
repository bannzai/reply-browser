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
    /// `AppModel.closedTabs`。この値を持たない版が保存した状態から読んだ時は nil。
    var closedTabs: [QuestionTab]?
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
    /// 閉じたタブのうち、返信が agent に届いたか (ページを作る側が書く `undelivered`・`delivered` のファイル) をまだ見ているもの。閉じた順。
    @Published private(set) var closedTabs: [QuestionTab] = []
    /// `closedTabs` のうち、返信が agent に届いていないとみなすタブと、その理由 (`ReplyFiles.undeliveredReason`)。`syncWithFiles` が更新する。
    @Published private(set) var undeliveredReasons: [QuestionTab.ID: String] = [:]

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
            // 開き直したページは、閉じた後の届いていない表示に出さない (届いたかは新しいタブの後の回のファイルで見る)。
            closedTabs.removeAll { $0.fileURL == fileURL }
            undeliveredReasons = undeliveredReasons.filter { id, _ in closedTabs.contains { $0.id == id } }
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
    /// - Returns: 返信欄が空か、ファイルに書けた時に true。
    @discardableResult
    func send(_ id: QuestionTab.ID) -> Bool {
        syncWithFiles()
        guard let tab = tabs.first(where: { $0.id == id }) else {
            errorMessage = "このページはほかの画面で閉じられたため、返信を送れませんでした"
            return false
        }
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

    /// タブを閉じ、閉じた印のファイルを作る。未送信の返信は捨てる。ほかの画面で閉じられたページには、閉じた印を足さない。
    func close(_ id: QuestionTab.ID) {
        syncWithFiles()
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs[index]
        do {
            try ReplyFiles.writeClosedMarker(for: tab.fileURL, now: now())
        } catch {
            errorMessage = "閉じた印のファイルを作れませんでした: \(error.localizedDescription)"
            return
        }
        removeTab(index: index)
    }

    /// アプリの外 (同じファイルの決まりで返信と閉じた印を書く、ほかの画面と、返信を届けたかを書くページを作る側) で起きたことを、タブへ写す。
    /// タブを開いた後の閉じた印があるページのタブを、閉じた印を足さずに一覧から外し、返信の数が変わっていれば表示を更新させ、
    /// 閉じたタブの、返信が届いていないとみなすかを読み直す。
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
        syncDelivery()
    }

    /// 閉じたページで、返信を届けたかを示すファイルが 1 つも出ないまま、閉じた印の時刻からこの秒数が経ったら、`closedTabs` から外す。
    // bannzai/castle の owner-question の見張りは、閉じた印を見てから 30 秒ごとに最大 120 回 (約 1 時間) 送り直し、その後は書かない。
    // 1 回の送り直しにかかる時間 (tmux-send-prompt の到達の確認で数秒) の分の余裕を見て 2 倍にする。
    // 上限を置くのは、届け先の見張りが無いページ (owner-question 以外が開いたページ) を見続けないため。
    static let deliveryWatchLimit: TimeInterval = 2 * 60 * 60

    /// 閉じたタブ `id` を、返信が届いたかを見るのをやめて `closedTabs` から外す (owner が「届いていない」の表示を消す時)。
    func dismissUndelivered(tabID id: QuestionTab.ID) {
        guard closedTabs.contains(where: { $0.id == id }) else { return }
        closedTabs.removeAll { $0.id == id }
        undeliveredReasons[id] = nil
        save()
    }

    /// `closedTabs` の、返信が届いていないとみなすタブの理由を読み直し、届いた・HTML が消えた・見る上限を過ぎたタブを外す。
    private func syncDelivery() {
        let reasons = Dictionary(uniqueKeysWithValues: closedTabs.compactMap { tab in
            ReplyFiles.undeliveredReason(html: tab.fileURL, openedAt: tab.openedAt).map { (tab.id, $0) }
        })
        let cutoff = ReplyFiles.timestamp(now().addingTimeInterval(-Self.deliveryWatchLimit))
        let watching = closedTabs.filter { tab in
            guard FileManager.default.fileExists(atPath: tab.fileURL.path) else { return false }
            if reasons[tab.id] != nil { return true }
            return ReplyFiles.latestTimestamp(kind: .delivered, html: tab.fileURL, openedAt: tab.openedAt) == nil
                && ReplyFiles.latestTimestamp(kind: .closed, html: tab.fileURL, openedAt: tab.openedAt).map { $0 >= cutoff } == true
        }
        if watching != closedTabs {
            closedTabs = watching
            save()
        }
        // HTML が消えたタブは、undelivered が残っていても見るのをやめたため、理由も出さない。
        let watchingReasons = reasons.filter { reason in watching.contains { $0.id == reason.key } }
        if watchingReasons != undeliveredReasons {
            undeliveredReasons = watchingReasons
        }
    }

    /// タブを一覧から外して `closedTabs` に移し、選んでいたタブなら隣のタブを選ぶ。そのタブを閉じる確認を出していれば取り下げる。
    /// 同じページの前の回の閉じたタブは、新しく閉じたタブに入れ替える (前の回のファイルは `openedAt` の前にあり、新しいタブでは数えない)。
    private func removeTab(index: Int) {
        let id = tabs[index].id
        closedTabs.removeAll { $0.fileURL == tabs[index].fileURL }
        // 送信しなかった下書きは、閉じたら残さない。
        var closed = tabs[index]
        closed.draft = ""
        closed.copiedText = ""
        closedTabs.append(closed)
        tabs.remove(at: index)
        reloadCounts[id] = nil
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
        closedTabs = (state.closedTabs ?? []).filter { FileManager.default.fileExists(atPath: $0.fileURL.path) }
        selection = tabs.contains { $0.id == state.selection } ? state.selection : tabs.first?.id
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(SavedState(tabs: tabs, selection: selection, closedTabs: closedTabs)).write(to: stateFile, options: .atomic)
        } catch {
            errorMessage = "開いているタブを保存できませんでした: \(error.localizedDescription)"
        }
    }
}
