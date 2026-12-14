import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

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
            switch model.requiresApproval(tabID: id) {
            case .some(true): Button("承認として送信して閉じる") { Task { await model.approveAndClose(tabID: id) } }
            case .some(false): Button("送信して閉じる") { model.sendAndClose(id) }
            case .none: EmptyView()
            }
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

    /// 表示しているページが承認の署名を求めていれば true。送信のボタンを承認のものに変える。読み込み中は nil。
    private var requiresApproval: Bool? {
        model.requiresApproval(tabID: tab.id)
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
            TextEditor(text: draft)
                .font(.body.monospaced())
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
                .accessibilityIdentifier(AccessibilityID.replyEditor)
            HStack {
                Button("返信せずに閉じる") { model.requestClose(tab.id) }
                    .accessibilityIdentifier(AccessibilityID.closeTabButton)
                Spacer()
                Button(requiresApproval == true ? "承認せずに送信" : "送信") { model.send(tab.id) }
                    .keyboardShortcut(.return, modifiers: [.command])
                    .disabled(isDraftEmpty)
                    .accessibilityIdentifier(AccessibilityID.sendButton)
                if requiresApproval == true {
                    Button("承認として送信して閉じる", systemImage: "touchid") {
                        Task { await model.approveAndClose(tabID: tab.id) }
                    }
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                    .buttonStyle(.borderedProminent)
                    .disabled(isDraftEmpty || model.signingTab != nil)
                    .accessibilityIdentifier(AccessibilityID.approveAndCloseButton)
                } else {
                    Button("送信して閉じる") { model.sendAndClose(tab.id) }
                        .keyboardShortcut(.return, modifiers: [.command, .shift])
                        .buttonStyle(.borderedProminent)
                        .disabled(isDraftEmpty || requiresApproval == nil)
                        .accessibilityIdentifier(AccessibilityID.sendAndCloseButton)
                }
            }
        }
        .padding(12)
        .background(.bar)
        .disabled(model.signingTab == tab.id)
    }
}

private extension String {
    /// ホームディレクトリの部分を `~` に縮めたパス。
    var abbreviatingHome: String {
        (self as NSString).abbreviatingWithTildeInPath
    }
}
