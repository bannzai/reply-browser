import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 起動時の引数 (`-<名前> <値>` の形で渡すと UserDefaults から読める)。テストが、保存先と開くページを差し替えるために使う。
enum LaunchOption {
    /// 開いているタブを保存するディレクトリ。無ければ Application Support の下。
    static let stateDirectory = "ReplyBrowserStateDirectory"
    /// 起動してすぐ開く HTML のパス。
    static let openFile = "ReplyBrowserOpenFile"
}

/// 質問のページを並べるウインドウ (アプリに 1 つだけ) の、SwiftUI の Scene の id。
let questionWindowID = "main"

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 質問のウインドウを開く SwiftUI の操作。既に開いていれば前面に出し、閉じていれば開き直す。
    /// ウインドウが最初に表示された時に入る (それより前は nil)。
    var openQuestionWindow: (() -> Void)?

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

    /// `open -a ReplyBrowser <HTML>` と Finder の「このアプリケーションで開く」で渡されたファイルを開き、
    /// 質問のウインドウを画面の前面に出す。ウインドウを最小化していても、閉じていても、ページを受け取るたびに出す。
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.isFileURL {
            model.open(url)
        }
        // AppKit は、アプリを前面にしても最小化したウインドウを戻さない。
        for window in application.windows where window.isMiniaturized {
            window.deminiaturize(nil)
        }
        openQuestionWindow?()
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

/// 質問のウインドウを開く SwiftUI の操作を AppDelegate に渡す、画面に何も描かないビュー。
/// `openWindow` はビューの中でしか取り出せないため、ウインドウの中身に重ねて置く。
private struct QuestionWindowOpenerInstaller: View {
    /// id を指定してウインドウを開く、SwiftUI の操作。
    @Environment(\.openWindow) private var openWindow
    /// 操作を渡す先。
    let delegate: AppDelegate

    /// 透明で大きさを主張しない中身。表示された時に、質問のウインドウを開く操作を delegate に渡す。
    var body: some View {
        Color.clear.onAppear {
            delegate.openQuestionWindow = { openWindow(id: questionWindowID) }
        }
    }
}

@main
struct ReplyBrowserApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Reply Browser", id: questionWindowID) {
            ContentView()
                .environmentObject(delegate.model)
                .frame(minWidth: 900, minHeight: 600)
                .background(QuestionWindowOpenerInstaller(delegate: delegate))
        }
        .defaultSize(width: 1280, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("開く…") { delegate.chooseFiles() }
                    .keyboardShortcut("o")
            }
        }
    }
}
