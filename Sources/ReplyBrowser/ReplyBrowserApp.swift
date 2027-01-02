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

/// アプリの設定の、UserDefaults のキーと既定値。キーの名前は、アプリの外 (ページを開く側) が `defaults read` で読むため README にも書く。
enum Preference {
    /// ページが届いた時に、アプリを前面に出すか (Bool)。
    static let comesToFrontOnArrival = "ComesToFrontOnArrival"
    /// `comesToFrontOnArrival` を owner が選んでいない時の値。
    // この設定を持たない版と同じ動き (届いたページを前面に出す) を、切り替えるまで変えないため。
    static let comesToFrontOnArrivalDefault = true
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

    /// このアプリの前に前面にあったアプリ。ページと一緒に前面に出されたアプリを、後ろへ戻す時の戻り先。
    private var previousApplication: NSRunningApplication?

    /// 設定の既定値を登録し、前面にあるほかのアプリを覚え始める。
    func applicationWillFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: [Preference.comesToFrontOnArrival: Preference.comesToFrontOnArrivalDefault])
        if let frontmost = NSWorkspace.shared.frontmostApplication, frontmost != .current {
            previousApplication = frontmost
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(anyApplicationDidActivate), name: NSWorkspace.didActivateApplicationNotification, object: nil
        )
    }

    /// ほかのアプリが前面になった時に、そのアプリを覚える。
    @objc private func anyApplicationDidActivate(_ notification: Notification) {
        guard let activated = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, activated != .current else { return }
        previousApplication = activated
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let path = UserDefaults.standard.string(forKey: LaunchOption.openFile) {
            model.open(URL(fileURLWithPath: path))
        }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(windowDidMiniaturize), name: NSWindow.didMiniaturizeNotification, object: nil)
        center.addObserver(self, selector: #selector(windowDidDeminiaturize), name: NSWindow.didDeminiaturizeNotification, object: nil)
        // 画像だけのクリップボードでは、文だけを扱う NSTextView は貼り付けを受け付けない (読める種類が無く、何も入らない) ため、
        // 返信欄へ届く前の ⌘V を見て画像を付ける。
        // 実測 (macOS 27.0): isRichText と importsGraphics が false の NSTextView に、PNG だけを置いたクリップボード
        // (種類は public.png・public.tiff とその旧名) を readSelection(from:) で渡すと false が返り、文は空のままだった。
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // self が無い (アプリの終了中) 時は、画像の貼り付けとして扱わず、キーの入力をそのまま渡す。
            MainActor.assumeIsolated { self?.attachPastedImage(for: event) == true } ? nil : event
        }
    }

    /// キーの入力 `event` が、返信欄での ⌘V で、クリップボードに画像だけがある時に、その画像をページと同じ場所のファイルにして、
    /// パスを返信欄のカーソルの位置 (選択範囲があれば入れ替えて) に入れる。
    /// - Returns: 画像の貼り付けとして扱った時に true (書けずに失敗の文を出した時を含む)。false の時は、キーの入力を今までどおり返信欄へ渡す。
    private func attachPastedImage(for event: NSEvent) -> Bool {
        guard PastedImage.isPasteShortcut(modifiers: event.modifierFlags, key: event.charactersIgnoringModifiers),
              let window = event.window, Self.isPageWindow(window),
              let editor = window.firstResponder as? NSTextView,
              let id = model.selection,
              let png = PastedImage.pngData(from: .general) else { return false }
        guard let file = model.attachImage(png: png, tabID: id) else { return true }
        let range = editor.selectedRange()
        editor.insertText(
            AppModel.attachmentText(path: file.path, after: (editor.string as NSString).substring(to: range.location)),
            replacementRange: range
        )
        return true
    }

    /// アプリが前面になった時刻。前面でない間は nil。
    private var activeSince: Date?

    /// 設定 `Preference.comesToFrontOnArrival` が false の時に、アプリが既に前面にあるのに、その知らせ (applicationDidBecomeActive) がまだ
    /// 届いていない間にページを受け取ると true。その知らせを受けるか、アプリが前面でなくなると false に戻る。
    // 起動していないアプリに `open -a` でページが渡されるとこの順になり、知らせはページから GitHub Actions の macOS 15 で 0.1〜0.6 秒遅れた
    // (https://github.com/bannzai/reply-browser/actions/runs/53247108584 )。
    private var quietArrivalPrecedesActivationNotice = false

    /// アプリが前面になった時刻を覚える。届いたページと一緒に前面になっていれば、前に使っていたアプリの後ろへ戻すか、隠す。
    func applicationDidBecomeActive(_ notification: Notification) {
        activeSince = Date()
        goBackIfArrivalBroughtToFront()
        quietArrivalPrecedesActivationNotice = false
    }

    /// アプリが前面でなくなったことを覚える。
    func applicationDidResignActive(_ notification: Notification) {
        activeSince = nil
        quietArrivalPrecedesActivationNotice = false
    }

    /// 質問のウインドウを最小化している間は true。
    private var windowIsMinimized = false

    /// 最小化した質問のウインドウが画面に戻った時刻。戻したことが無ければ nil。
    private var windowRestoredAt: Date?

    /// 質問のウインドウを最小化したことを覚える。
    @objc private func windowDidMiniaturize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, Self.isPageWindow(window) else { return }
        windowIsMinimized = true
    }

    /// 最小化した質問のウインドウが画面に戻った時刻を覚える。
    @objc private func windowDidDeminiaturize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, Self.isPageWindow(window) else { return }
        windowIsMinimized = false
        windowRestoredAt = Date()
    }

    /// `open -a ReplyBrowser <HTML>` と Finder の「このアプリケーションで開く」で渡されたファイルを開く。
    /// owner がページを読んでいる最中 (`ownerIsReading`) に届いたページは、一覧に足すだけで、表示しているページもウインドウも変えない。
    /// 質問のウインドウを最小化している時・閉じている時は、ウインドウを画面に出す。
    /// 設定 `Preference.comesToFrontOnArrival` が false の時は、ウインドウを画面に出さず、`open -a` が前面にしたアプリを、前に使っていたアプリの後ろへ戻す。
    /// ただし Finder から開いたページでは、true の時と同じに扱う。
    func application(_ application: NSApplication, open urls: [URL]) {
        let pageWindow = application.windows.first(where: Self.isPageWindow)
        let arrivedAt = Date()
        let keepingSelection = Self.ownerIsReading(
            activeSince: activeSince,
            windowRestoredAt: windowRestoredAt,
            // 質問のウインドウがまだ無い時は、読んでいるページが画面に無いため、出ていないものとして扱う。
            pageWindowIsShown: !windowIsMinimized && pageWindow.map { $0.isVisible && !$0.isMiniaturized } ?? false,
            now: arrivedAt
        )
        for url in urls where url.isFileURL {
            model.open(url, keepingSelection: keepingSelection)
        }
        guard UserDefaults.standard.bool(forKey: Preference.comesToFrontOnArrival) || Self.currentArrivalIsFromFinder() else {
            quietArrivalAt = arrivedAt
            if activeSince == nil, application.isActive {
                quietArrivalPrecedesActivationNotice = true
            }
            goBackIfArrivalBroughtToFront()
            return
        }
        if let pageWindow, pageWindow.isMiniaturized {
            pageWindow.deminiaturize(nil)
        } else if let pageWindow, !pageWindow.isVisible {
            pageWindow.makeKeyAndOrderFront(nil)
        }
        application.activate(ignoringOtherApps: true)
    }

    /// 今受け取っているページが、owner が Finder の「このアプリケーションで開く」で自分で開いたものか。送り主が分からない時は false を返す。
    /// `application(_:open:)` の中でだけ正しい値を返す。
    private static func currentArrivalIsFromFinder() -> Bool {
        NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))
            .flatMap { NSRunningApplication(processIdentifier: $0.int32Value) }?.bundleIdentifier == "com.apple.finder"
    }

    /// 設定 `Preference.comesToFrontOnArrival` が false の時に、最後にページを受け取った時刻。受け取ったことが無い時と、そのページと一緒に
    /// 前面になったアプリを後ろへ戻した後は nil。
    private var quietArrivalAt: Date?

    /// 設定 `Preference.comesToFrontOnArrival` が false の時に届いたページと一緒にアプリが前面になっていれば、前に使っていたアプリの後ろへ戻す。
    /// 前に使っていたアプリが分からない時は、アプリを隠す。owner が前から前面に出していたアプリは変えない。
    // ページを受け取った時と、前面になった知らせを受けた時の両方で呼ぶ。`open -a` の後にこの 2 つが届く順は決まっておらず、GitHub Actions の
    // macOS で 150 回測ると、5 回はページが先に届いた (https://github.com/bannzai/reply-browser/actions/runs/53238718387 )。
    private func goBackIfArrivalBroughtToFront() {
        guard let quietArrivalAt, let activeSince,
              quietArrivalPrecedesActivationNotice || Self.arrivalBroughtToFront(activeSince: activeSince, arrivedAt: quietArrivalAt)
        else { return }
        self.quietArrivalAt = nil
        guard let previousApplication else {
            // 起動していないアプリに `open -a` でページが渡されると、起動した時には既に前面にあり、前に使っていたアプリが分からない
            // (実測: https://github.com/bannzai/reply-browser/actions/runs/53242020069 )。アプリを隠すと、macOS が前のアプリを前面に戻す。
            NSApp.hide(nil)
            return
        }
        if let pageWindow = NSApp.windows.first(where: Self.isPageWindow), pageWindow.isVisible {
            pageWindow.orderBack(nil)
        }
        // macOS 14 からの activate は要求で、前面のアプリが先に譲ると通りやすくなる
        // (https://developer.apple.com/documentation/appkit/nsapplication/yieldactivation(to:) )。
        NSApp.yieldActivation(to: previousApplication)
        previousApplication.activate()
    }

    /// アプリが前面になったのを、ページを渡した `open -a` によるものとみなすか。前面になった後にページを受け取った時は、その差が
    /// `arrivalGrace` 秒より短い時に、ページを受け取った後に前面になった時は、その差が `activationDelayLimit` 秒より短い時に true を返す。
    nonisolated static func arrivalBroughtToFront(activeSince: Date, arrivedAt: Date) -> Bool {
        let activationDelay = activeSince.timeIntervalSince(arrivedAt)
        return activationDelay > -arrivalGrace && activationDelay < activationDelayLimit
    }

    /// ページを受け取ってからこの秒数が経った後に前面になったアプリは、owner が自分で前面に出したものとみなす。
    // ページが先に届いた回の、前面になった知らせまでの時間は、GitHub Actions の macOS 15 と 26 で `open -a` を 300 回実行して最長 0.33 秒だった
    // (https://github.com/bannzai/reply-browser/actions/runs/53239773023 がその最長の回)。長くするほど、ページが届いた直後に owner が自分で
    // 前面に出したアプリを後ろへ戻してしまうため、最長の値に余裕を足した長さにとどめる。
    nonisolated static let activationDelayLimit: TimeInterval = 0.5

    /// window が質問のウインドウか。最小化している時・閉じている時も true を返す。
    // 最小化したウインドウは canBecomeMain が false を返すため、最小化できるウインドウであることで見分ける
    // (開くダイアログ等のパネルと、文字入力の候補を出すシステムのウインドウは最小化できない)。
    static func isPageWindow(_ window: NSWindow) -> Bool {
        !(window is NSPanel) && window.styleMask.contains(.miniaturizable)
    }

    /// ページを受け取った時に、owner が今のページを読んでいる最中とみなすか。
    /// 質問のウインドウが画面に出ていて、アプリが前面になってからも、最小化したウインドウが画面に戻ってからも
    /// `arrivalGrace` 秒以上が経っている時に true を返す。
    /// - Parameters:
    ///   - activeSince: アプリが前面になった時刻。前面でなければ nil。
    ///   - windowRestoredAt: 最小化した質問のウインドウが画面に戻った時刻。戻したことが無ければ nil。
    ///   - pageWindowIsShown: 質問のウインドウが画面に出ているか (最小化・閉じている時は false)。
    ///   - now: ページを受け取った時刻。
    nonisolated static func ownerIsReading(activeSince: Date?, windowRestoredAt: Date?, pageWindowIsShown: Bool, now: Date) -> Bool {
        guard let activeSince, pageWindowIsShown else { return false }
        return now.timeIntervalSince(max(activeSince, windowRestoredAt ?? activeSince)) >= arrivalGrace
    }

    /// アプリが前面になってから、または最小化したウインドウが画面に戻ってから、この秒数が経つまでは、owner が読んでいる最中とみなさない。
    /// アプリが前面になってからこの秒数が経つまでに届いたページは、アプリを前面にしたのと同じ `open -a` によるものとみなす。
    // `open -a` は、ページを渡すのと一緒にアプリを前面にする。多くの回ではページより先に前面になり、ほかのアプリを使っていた時に届いた
    // ページでも、受け取った時点でアプリは前面にある (GitHub Actions の macOS で測ると、前面になってから 0.07〜0.12 秒後にページが届いた。
    // https://github.com/bannzai/reply-browser/actions/runs/49424478530 )。最小化したウインドウは、ページを受け取った
    // `application(_:open:)` が画面に戻す。前面になった・画面に戻った直後に届いたページは、owner が読み始める前に届いたものとして扱う。
    nonisolated static let arrivalGrace: TimeInterval = 1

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

    /// 質問のウインドウを 1 度でも作ったか。作った後のウインドウは、閉じても最小化しても残る。
    @State private var pageWindowWasCreated = false

    var body: some Scene {
        Window("Reply Browser", id: "main") {
            ContentView()
                .environmentObject(delegate.model)
                .frame(minWidth: 900, minHeight: 600)
                .onAppear { pageWindowWasCreated = true }
        }
        .defaultSize(width: 1280, height: 860)
        // 質問のウインドウを作った後は、ウインドウの scene に、外から届いたファイルを受けさせない。受けさせると、SwiftUI はページが届くたびに、
        // 画面に出ているウインドウを閉じて出し直し、ウインドウが一度消えてから現れる (GitHub Actions の macOS 26 で、ページが届くたびに
        // NSWindowWillClose → NSWindowDidOrderOffScreen → NSWindowDidBecomeKey の通知が `application(_:open:)` より前に並ぶのを記録した。
        // https://github.com/bannzai/reply-browser/actions/runs/49717418757 )。作った後のウインドウを画面に出すのは
        // `AppDelegate.application(_:open:)` が行う。ウインドウを作る前 (アプリが起動していない時に `open -a` でページを渡された時) は、
        // scene に受けさせてウインドウを作らせる (受けさせないと、起動したアプリにウインドウが出ない。
        // https://github.com/bannzai/reply-browser/actions/runs/49724347832 の testAPageOpenedWhileTheAppIsNotRunningIsShownInAWindow の失敗)。
        .handlesExternalEvents(matching: pageWindowWasCreated ? [] : ["*"])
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
