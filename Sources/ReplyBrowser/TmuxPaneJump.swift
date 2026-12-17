import AppKit
import Foundation
import WebKit

/// 実行したコマンド 1 回の結果。
struct CommandResult: Equatable {
    /// 終了コード。起動できなかった時・時間切れで止めた時・シグナルで終わった時は nil。
    let status: Int32?
    /// 標準出力の文。
    let output: String
    /// 標準エラーの文。起動できなかった時はその理由、時間切れで止めた時は止めた旨の文。
    let errorOutput: String
}

/// ページの中の、質問した tmux の pane へ移るリンクの扱い。
///
/// 質問のページを作る側 (bannzai/castle の owner-question) が、質問した pane の場所をこのリンクにして書く。
/// owner がリンクを押すと、tmux に接続している端末のうち最後に操作したものを、その pane へ切り替え、端末のアプリを前面に出す。
struct TmuxPaneJump {
    /// リンクの URL の scheme。
    static let scheme = "reply-browser"
    /// リンクの URL の host。
    static let host = "tmux-pane"
    /// pane の id を渡すクエリの名前。
    static let paneQueryName = "id"

    /// tmux の実行ファイルを探す場所。前から順に探す。
    // Finder・`open -a` から起動したアプリの PATH には Homebrew の場所が無いため、絶対パスで探す
    // (`launchctl getenv PATH` は空だった。macOS 27.0 での実測)。Apple silicon の Homebrew・Intel の Homebrew・MacPorts の順。
    static let tmuxCandidates = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/opt/local/bin/tmux"]

    /// 絶対パスの実行ファイルを引数付きで実行し、終わるまで待って結果を返す。
    var run: (_ executable: String, _ arguments: [String]) -> CommandResult
    /// パスに実行できるファイルがあるか。
    var isExecutable: (_ path: String) -> Bool
    /// pid のプロセスが画面を持つアプリなら前面に出して true を返す。アプリでなければ何もせず false を返す。
    var activateApplication: (_ pid: pid_t) -> Bool

    /// pane へ移るリンクの URL から、pane の id (`%12` の形) を取り出す。pane へ移るリンクでない URL と、id が pane の id の形でない URL は nil を返す。
    /// - Parameters:
    ///   - navigationType: ページの移動のきっかけ。WebKit がリンクを押した移動 (`.linkActivated`) とした時だけ、pane へ移るリンクとして扱う。
    ///   - url: 移動先の URL。
    static func paneID(navigationType: WKNavigationType, url: URL?) -> String? {
        guard navigationType == .linkActivated,
              let url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == scheme,
              components.host?.lowercased() == host else { return nil }
        return components.queryItems?.first { $0.name == paneQueryName }?.value.flatMap { $0.wholeMatch(of: #/%[0-9]+/#) == nil ? nil : $0 }
    }

    /// tmux に接続している端末のうち最後に操作したものを pane へ切り替え、その端末のアプリを前面に出す。
    /// - Parameter paneID: tmux の pane の id (`%12` の形)。
    /// - Returns: 移れた時は nil。移れなかった時と、移れたが端末のアプリを前面に出せなかった時は、画面に出す理由の文。
    func jump(paneID: String) -> String? {
        guard let tmux = Self.tmuxCandidates.first(where: isExecutable) else {
            return "tmux が見つかりません (探した場所: \(Self.tmuxCandidates.joined(separator: " ")))"
        }
        // Finder・`open -a` から起動したアプリには LANG が無く、tmux は UTF-8 でない端末への出力のタブを `_` に置き換える
        // (`env -i tmux list-clients -F` での実測。tmux 3.8)。`-u` で UTF-8 として扱わせると、タブがそのまま出る (同じ実測)。
        // `client_activity` は、端末が最後に操作された時刻 (tmux のマニュアルの FORMATS「client_activity: Time client last had activity」。tmux 3.8)。
        let listed = run(tmux, ["-u", "list-clients", "-F", "#{client_activity}\t#{client_pid}\t#{client_name}"])
        guard let client = Self.lastUsedClient(listing: listed.output) else {
            return "tmux に接続している端末がありません\(Self.detail(result: listed))"
        }
        let switched = run(tmux, ["-u", "switch-client", "-c", client.name, "-t", paneID])
        guard switched.status == 0 else {
            return "tmux の pane \(paneID) へ移れませんでした\(Self.detail(result: switched))"
        }
        var pid = client.pid
        // pid 1 (launchd) まで辿っても画面を持つアプリが無ければ、端末のアプリは見つからない。
        while pid > 1 {
            if activateApplication(pid) {
                return nil
            }
            guard let parent = pid_t(run("/bin/ps", ["-o", "ppid=", "-p", String(pid)]).output.trimmingCharacters(in: .whitespacesAndNewlines)) else { break }
            pid = parent
        }
        return "tmux の pane \(paneID) へ移りましたが 端末のアプリを前面に出せませんでした"
    }

    /// `list-clients` の出力 (1 行が「最後に操作した時刻 (秒)・pid・名前」のタブ区切り) から、最後に操作した端末の pid と名前を返す。
    /// 読める行が無ければ nil を返す。同じ時刻の端末が複数あれば、先に出た方を返す。
    static func lastUsedClient(listing: String) -> (pid: pid_t, name: String)? {
        var latest: (activity: Int, pid: pid_t, name: String)?
        for line in listing.split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 3, let activity = Int(fields[0]), let pid = pid_t(fields[1]), !fields[2].isEmpty else { continue }
            if latest == nil || activity > latest!.activity {
                latest = (activity, pid, String(fields[2]))
            }
        }
        return latest.map { ($0.pid, $0.name) }
    }

    /// 失敗したコマンドの標準エラーを、理由の文の後ろに続ける形にする。標準エラーが空なら空文字列を返す。
    private static func detail(result: CommandResult) -> String {
        let message = result.errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? "" : ": \(message)"
    }
}

extension TmuxPaneJump {
    /// tmux と ps の 1 回の実行を待つ秒数。
    // どちらも普段は 0.1 秒かからずに終わる (手元での実測)。リンクを押した時の処理はアプリの画面の処理と同じスレッドで待つため、
    // tmux のサーバーが応答しない時にアプリが固まり続けないよう、owner が待てる長さで打ち切る。
    static let commandTimeout: TimeInterval = 3

    /// 絶対パスの実行ファイルを引数付きで実行し、終わるまで待って結果を返す。
    /// timeout 秒たっても終わらなければ、プロセスを止め、出力を読まずに、終了コードを nil、標準エラーの文を時間切れで止めた旨の文にして返す。
    /// 出力は終わった後に読むため、パイプの容量 (macOS では 64KB) を超える出力を出すコマンドは、書き込みで止まって時間切れになる。数行を出すコマンドに使う。
    static func runProcess(executable: String, arguments: [String], timeout: TimeInterval) -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let output = Pipe()
        let errorOutput = Pipe()
        process.standardOutput = output
        process.standardError = errorOutput
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            return CommandResult(status: nil, output: "", errorOutput: error.localizedDescription)
        }
        // 出力を読み切るのを待つと、応答しない tmux のサーバーに対しては、上限を過ぎても戻らない。tmux のクライアントは SIGTERM を受けても
        // サーバーの応答を待ち続け、サーバーが動き出すと終了コード 0 で終わる (SIGSTOP で止めたサーバーでの実測。tmux 3.8)。
        // そのため、終わるのを上限まで待ち、過ぎたら出力を読まずに SIGKILL で止めて戻る。
        guard finished.wait(timeout: .now() + timeout) == .success else {
            kill(process.processIdentifier, SIGKILL)
            return CommandResult(status: nil, output: "", errorOutput: "\(Int(timeout)) 秒たっても終わらなかったため止めました")
        }
        return CommandResult(
            status: process.terminationReason == .exit ? process.terminationStatus : nil,
            output: String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
            errorOutput: String(decoding: errorOutput.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        )
    }
}

extension TmuxPaneJump {
    /// 実物のコマンドとアプリを使う、アプリが使う組み合わせ。
    @MainActor static let live = TmuxPaneJump(
        run: { runProcess(executable: $0, arguments: $1, timeout: commandTimeout) },
        isExecutable: { FileManager.default.isExecutableFile(atPath: $0) },
        activateApplication: { pid in
            guard let application = NSRunningApplication(processIdentifier: pid), application.activationPolicy == .regular else { return false }
            // macOS 14 からは、前面のアプリが譲らないと、ほかのアプリの activate が通らないことがある
            // (出典: https://developer.apple.com/documentation/appkit/nsapplication/yieldactivation(to:) )。
            NSApplication.shared.yieldActivation(to: application)
            return application.activate()
        }
    )
}
