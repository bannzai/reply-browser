import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 起動時の引数 (`-<名前> <値>` の形で渡すと UserDefaults から読める)。UI テストが、保存先と開くページを差し替えるために使う。
enum LaunchOption {
    /// 開いているタブを保存するディレクトリ。無ければ Application Support の下。
    static let stateDirectory = "ReplyBrowserStateDirectory"
    /// 起動してすぐ開く HTML のパス。
    static let openFile = "ReplyBrowserOpenFile"
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model: AppModel = {
        let defaults = UserDefaults.standard
        let directory: URL
        if let path = defaults.string(forKey: LaunchOption.stateDirectory) {
            directory = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            directory = support.appendingPathComponent("ReplyBrowser", isDirectory: true)
        }
        return AppModel(stateDirectory: directory)
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let path = UserDefaults.standard.string(forKey: LaunchOption.openFile) {
            model.open(URL(fileURLWithPath: path))
        }
    }

    /// `open -a ReplyBrowser <HTML>` と Finder の「このアプリケーションで開く」で渡されたファイルを開く。
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.isFileURL {
            model.open(url)
        }
        application.activate(ignoringOtherApps: true)
    }

    /// ウインドウを閉じてもアプリは終了しない。開いている質問ページを残し、次に開いたページを受けるため。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.html]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach(model.open)
    }
}

@main
struct ReplyBrowserApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Reply Browser", id: "main") {
            ContentView()
                .environmentObject(delegate.model)
                .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1280, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("開く…") { delegate.chooseFiles() }
                    .keyboardShortcut("o")
            }
            CommandMenu("質問") {
                Button("前の質問") { delegate.model.selectTab(offsetBy: -1) }
                    .keyboardShortcut("[", modifiers: [.command, .shift])
                Button("次の質問") { delegate.model.selectTab(offsetBy: 1) }
                    .keyboardShortcut("]", modifiers: [.command, .shift])
            }
        }
    }
}
