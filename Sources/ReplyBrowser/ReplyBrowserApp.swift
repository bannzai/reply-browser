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

    /// アプリが前面になった時刻。前面でない間は nil。
    private var activeSince: Date?

    /// アプリが前面になった時刻を覚える。
    func applicationDidBecomeActive(_ notification: Notification) {
        activeSince = Date()
    }

    /// アプリが前面でなくなったことを覚える。
    func applicationDidResignActive(_ notification: Notification) {
        activeSince = nil
    }

    /// `open -a ReplyBrowser <HTML>` と Finder の「このアプリケーションで開く」で渡されたファイルを開く。
    /// owner がページを読んでいる最中 (`ownerIsReading`) に届いたページは、一覧に足すだけで、表示しているページを変えない。
    func application(_ application: NSApplication, open urls: [URL]) {
        let keepingSelection = Self.ownerIsReading(
            activeSince: activeSince,
            pageWindowIsShown: application.windows.contains { $0.canBecomeMain && $0.isVisible && !$0.isMiniaturized },
            now: Date()
        )
        for url in urls where url.isFileURL {
            model.open(url, keepingSelection: keepingSelection)
        }
        application.activate(ignoringOtherApps: true)
    }

    /// ページを受け取った時に、owner が今のページを読んでいる最中とみなすか。
    /// アプリが `activationGrace` 秒より前から前面にあり、質問のウインドウが画面に出ている時に true を返す。
    /// - Parameters:
    ///   - activeSince: アプリが前面になった時刻。前面でなければ nil。
    ///   - pageWindowIsShown: 質問のウインドウが画面に出ているか (最小化・閉じている時は false)。
    ///   - now: ページを受け取った時刻。
    nonisolated static func ownerIsReading(activeSince: Date?, pageWindowIsShown: Bool, now: Date) -> Bool {
        guard let activeSince, pageWindowIsShown else { return false }
        return now.timeIntervalSince(activeSince) >= activationGrace
    }

    /// 前面になってからこの秒数が経つまでは、owner が読んでいる最中とみなさない。
    // `open -a` は、ページを渡すのと一緒にアプリを前面にする。前面への切り替えがページより先に届くと、ほかのアプリを使っていた時に
    // 届いたページでも、受け取った時点でアプリは前面にある。どちらが先に届くかを macOS は定めていないため、前面になった直後に
    // 届いたページは、そのページを渡した `open -a` が前面にしたものとして扱う。
    nonisolated static let activationGrace: TimeInterval = 1

    /// ウインドウを閉じてもアプリは終了しない。開いている質問ページを残し、次に開いたページを受けるため。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.html]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach { model.open($0) }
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
