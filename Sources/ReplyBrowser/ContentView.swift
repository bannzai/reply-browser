import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    /// アプリの外で書かれた返信と閉じた印と、返信を届けたかを示すファイルを見に行く間隔 (秒)。
    // 質問した側が閉じた印を見に行く既定の間隔 (bannzai/castle の owner-question の OWNER_QUESTION_POLL_SECONDS の既定 2 秒) に合わせる。
    // 読むのは開いているタブと、届いたかを見ている閉じたタブのディレクトリの一覧と、いちばん新しい undelivered のファイルの中身だけ。
    static let fileSyncInterval: TimeInterval = 2

    var body: some View {
        NavigationSplitView {
            TabListView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 280, max: 420)
        } detail: {
            if let selected = model.selectedTab {
                VSplitView {
                    ZStack {
                        // 選んでいないページも表示したままにする。作り直すと、ページの中で選んだ答えや開いた箇所が消えるため。
                        ForEach(model.tabs) { tab in
                            WebPage(tab: tab, reloadCount: model.reloadCounts[tab.id, default: 0], model: model)
                                .opacity(tab.id == selected.id ? 1 : 0)
                                .zIndex(tab.id == selected.id ? 1 : 0)
                                .allowsHitTesting(tab.id == selected.id)
                                .accessibilityHidden(tab.id != selected.id)
                        }
                    }
                    .frame(minHeight: 240)
                    ReplyPane(tab: selected)
                        .frame(minHeight: 150, idealHeight: 200)
                }
                .navigationTitle(selected.title)
                .navigationSubtitle(selected.fileURL.path.abbreviatingHome)
            } else {
                ContentUnavailableView(
                    "質問はありません",
                    systemImage: "tray",
                    description: Text("HTML のファイルをこのアプリで開くと ここに並びます")
                )
                .navigationTitle("Reply Browser")
            }
        }
        .confirmationDialog(
            "未送信の返信があります",
            isPresented: Binding(
                get: { model.closeConfirmation != nil },
                set: { if !$0 { model.closeConfirmation = nil } }
            ),
            presenting: model.closeConfirmation
        ) { id in
            Button("送信して閉じる") { model.sendAndClose(id) }
            Button("送信せずに閉じる", role: .destructive) { model.close(id) }
            Button("キャンセル", role: .cancel) {}
        } message: { _ in
            Text("返信欄に書いた文は まだ送信されていません")
        }
        .alert(
            "操作に失敗しました",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            ),
            presenting: model.errorMessage
        ) { _ in
            Button("OK") {}
        } message: { message in
            Text(message)
        }
        .onReceive(Timer.publish(every: Self.fileSyncInterval, on: .main, in: .common).autoconnect()) { _ in
            model.syncWithFiles()
        }
    }
}

/// サイドバー: 開いている質問ページの一覧。
private struct TabListView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        List(selection: $model.selection) {
            ForEach(model.tabs) { tab in
                TabRow(tab: tab, replyCount: model.replyCount(for: tab))
                    .tag(tab.id)
                    .contextMenu {
                        Button("Finder で表示") {
                            NSWorkspace.shared.activateFileViewerSelecting([tab.fileURL])
                        }
                        Button("閉じる") { model.requestClose(tab.id) }
                    }
            }
        }
        .accessibilityIdentifier(AccessibilityID.tabList)
        // 開いているタブの有無・選んでいるタブに依らず出すため、ページの側ではなくサイドバーの上に置く。
        .safeAreaInset(edge: .top) {
            UndeliveredList()
        }
        .safeAreaInset(edge: .bottom) {
            Text("質問 \(model.tabs.count) 件")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
        }
    }
}

private struct TabRow: View {
    let tab: QuestionTab
    let replyCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(tab.title)
                .font(.body.weight(.medium))
                .lineLimit(2)
            Text(tab.fileURL.deletingLastPathComponent().path.abbreviatingHome)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
            if replyCount > 0 {
                Label("返信 \(replyCount) 件", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            } else if !tab.draft.isEmpty {
                Label("未送信の返信あり", systemImage: "pencil.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else {
                Label("返信待ち", systemImage: "circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

/// サイドバーの上: 閉じたタブのうち、返信が agent に届いていないとみなす質問と、その理由。届いていない質問が無ければ何も出さない。
private struct UndeliveredList: View {
    /// 閉じたタブと、返信が届いていないとみなすタブの理由を持つモデル。
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if model.closedTabs.contains(where: { model.undeliveredReasons[$0.id] != nil }) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(model.closedTabs) { tab in
                    if let reason = model.undeliveredReasons[tab.id] {
                        UndeliveredRow(tab: tab, reason: reason) {
                            model.dismissUndelivered(tabID: tab.id)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AccessibilityID.undeliveredList)
        }
    }
}

/// 返信が agent に届いていない、閉じた質問 1 つの行。
private struct UndeliveredRow: View {
    /// 閉じた質問のタブ。題と、Finder で表示するページのファイルを使う。
    let tab: QuestionTab
    /// ページを作る側が書いた、届けられない理由。空なら理由の行を出さない。
    let reason: String
    /// owner が表示を消した時に呼ぶ。
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Label("返信が agent に届いていません", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                Text(tab.title)
                    .font(.callout)
                    .lineLimit(2)
                if !reason.isEmpty {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Button(action: dismiss) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("この表示を消す (届いたかを見るのをやめる)")
            .accessibilityLabel("表示を消す")
        }
        .padding(8)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
        .contextMenu {
            Button("Finder で表示") {
                NSWorkspace.shared.activateFileViewerSelecting([tab.fileURL])
            }
        }
    }
}

/// ページの下の返信欄。書いた文を返信のファイルとして送信する。
private struct ReplyPane: View {
    @EnvironmentObject private var model: AppModel
    let tab: QuestionTab

    private var draft: Binding<String> {
        Binding(
            get: { model.tabs.first { $0.id == tab.id }?.draft ?? "" },
            set: { model.setDraft($0, for: tab.id) }
        )
    }

    private var isDraftEmpty: Bool {
        tab.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("返信")
                    .font(.headline)
                Text("ページの Copy response を押すと 答えがここに入ります")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("送信済み \(model.replyCount(for: tab)) 件")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(AccessibilityID.replyCount)
            }
            ReplyEditor(text: draft)
                .id(tab.id)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
            HStack {
                Button("返信せずに閉じる") { model.requestClose(tab.id) }
                    .accessibilityIdentifier(AccessibilityID.closeTabButton)
                Spacer()
                Button("送信") { model.send(tab.id) }
                    .keyboardShortcut(.return, modifiers: [.command])
                    .disabled(isDraftEmpty)
                    .accessibilityIdentifier(AccessibilityID.sendButton)
                Button("送信して閉じる") { model.sendAndClose(tab.id) }
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                    .buttonStyle(.borderedProminent)
                    .disabled(isDraftEmpty)
                    .accessibilityIdentifier(AccessibilityID.sendAndCloseButton)
            }
        }
        .padding(12)
        .background(.bar)
    }
}

private extension String {
    /// ホームディレクトリの部分を `~` に縮めたパス。
    var abbreviatingHome: String {
        (self as NSString).abbreviatingWithTildeInPath
    }
}
