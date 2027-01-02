import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    /// アプリの外で書かれた返信と閉じた印を見に行く間隔 (秒)。
    // 質問した側が閉じた印を見に行く既定の間隔 (bannzai/castle の owner-question の OWNER_QUESTION_POLL_SECONDS の既定 2 秒) に合わせる。
    // 読むのは開いているタブのディレクトリの一覧だけ。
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
                    if model.replyNotAcceptedTabIDs.contains(selected.id) {
                        ReplyNotAcceptedPane(tab: selected)
                    } else {
                        ReplyPane(tab: selected)
                            .frame(minHeight: 150, idealHeight: 200)
                    }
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
            if !model.replyNotAcceptedTabIDs.contains(id) {
                Button("送信して閉じる") { model.sendAndClose(id) }
            }
            Button("送信せずに閉じる", role: .destructive) { model.close(id) }
            Button("キャンセル", role: .cancel) {}
        } message: { id in
            Text(
                model.replyNotAcceptedTabIDs.contains(id)
                    ? "このページは返信を受け取らないため 返信欄に書いた文は送信できません"
                    : "返信欄に書いた文は まだ送信されていません"
            )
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
    /// ページが届いた時に、アプリを前面に出すか。アプリを終了しても残る。
    @AppStorage(Preference.comesToFrontOnArrival) private var comesToFrontOnArrival = Preference.comesToFrontOnArrivalDefault

    var body: some View {
        List(selection: $model.selection) {
            ForEach(model.tabs) { tab in
                TabRow(tab: tab, replyCount: model.replyCount(for: tab), acceptsReply: !model.replyNotAcceptedTabIDs.contains(tab.id))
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
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("質問が届いたら前面に出す", isOn: $comesToFrontOnArrival)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .accessibilityIdentifier(AccessibilityID.comesToFrontToggle)
                Text("質問 \(model.tabs.count) 件")
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }
}

private struct TabRow: View {
    let tab: QuestionTab
    let replyCount: Int
    /// ページが返信を受け取るか。false の行には「返信待ち」を出さない。
    let acceptsReply: Bool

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
            } else if acceptsReply {
                Label("返信待ち", systemImage: "circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

/// 返信を受け取らないページの下に、返信欄の代わりに出す帯。返信を送れない理由と、タブを閉じるボタンだけを置く。
private struct ReplyNotAcceptedPane: View {
    /// タブを閉じる操作の渡し先。
    @EnvironmentObject private var model: AppModel
    /// 選んでいるタブ。
    let tab: QuestionTab

    var body: some View {
        HStack {
            Text("このページは読むだけのページです。返信は受け取りません")
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(AccessibilityID.replyNotAccepted)
            Spacer()
            Button("閉じる") { model.requestClose(tab.id) }
                .accessibilityIdentifier(AccessibilityID.closeTabButton)
        }
        .padding(12)
        .background(.bar)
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
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                    .disabled(isDraftEmpty)
                    .accessibilityIdentifier(AccessibilityID.sendButton)
                Button("送信して閉じる") { model.sendAndClose(tab.id) }
                    .keyboardShortcut(.return, modifiers: [.command])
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
