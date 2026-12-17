import WebKit
import XCTest
@testable import ReplyBrowser

/// ページの中の、質問した tmux の pane へ移るリンクの読み取りと、pane へ移る時に実行するコマンドを確かめる。
final class TmuxPaneJumpTests: XCTestCase {
    /// 実行されたコマンド (実行ファイルと引数) を、実行の順に残す入れ物。
    private final class Recorder {
        /// 実行されたコマンド。
        var commands: [[String]] = []
        /// 前面に出すよう求められた pid。
        var activated: [pid_t] = []
    }

    /// 偽物のコマンドとアプリで動く TmuxPaneJump を作る。
    /// - Parameters:
    ///   - installed: 実行できるファイルがあることにするパス。
    ///   - clients: `list-clients` が出す文。
    ///   - switchResult: `switch-client` の結果。
    ///   - parents: `ps` が答える、pid ごとの親の pid。
    ///   - applications: 画面を持つアプリであることにする pid。
    private func makeJump(
        recorder: Recorder,
        installed: Set<String> = ["/opt/homebrew/bin/tmux"],
        clients: String = "100\t500\t/dev/ttys001\n",
        switchResult: CommandResult = CommandResult(status: 0, output: "", errorOutput: ""),
        parents: [pid_t: pid_t] = [500: 400, 400: 300, 300: 1],
        applications: Set<pid_t> = [300]
    ) -> TmuxPaneJump {
        TmuxPaneJump(
            run: { executable, arguments in
                recorder.commands.append([executable] + arguments)
                switch arguments.first(where: { $0 != "-u" }) {
                case "list-clients":
                    return CommandResult(status: 0, output: clients, errorOutput: "")
                case "switch-client":
                    return switchResult
                default:
                    guard let pid = arguments.last.flatMap({ pid_t($0) }), let parent = parents[pid] else {
                        return CommandResult(status: 1, output: "", errorOutput: "")
                    }
                    return CommandResult(status: 0, output: "  \(parent)\n", errorOutput: "")
                }
            },
            isExecutable: { installed.contains($0) },
            activateApplication: { pid in
                recorder.activated.append(pid)
                return applications.contains(pid)
            }
        )
    }

    /// 押された pane へ移るリンクから、URL の形の pane の id を元の形に戻して取り出す。
    func testAPaneLinkGivesThePaneID() throws {
        XCTAssertEqual(TmuxPaneJump.paneID(navigationType: .linkActivated, url: try XCTUnwrap(URL(string: "reply-browser://tmux-pane?id=%2512"))), "%12")
    }

    /// scheme か host が違うリンクは、id が pane の id の形でも pane へ移るリンクとして扱わない。
    func testALinkOfAnotherSchemeOrHostIsNotAPaneLink() throws {
        XCTAssertNil(TmuxPaneJump.paneID(navigationType: .linkActivated, url: try XCTUnwrap(URL(string: "https://tmux-pane?id=%2512"))))
        XCTAssertNil(TmuxPaneJump.paneID(navigationType: .linkActivated, url: try XCTUnwrap(URL(string: "reply-browser://other?id=%2512"))))
        XCTAssertNil(TmuxPaneJump.paneID(navigationType: .linkActivated, url: try XCTUnwrap(URL(string: "file:///tmp/question.html?id=%2512"))))
    }

    /// pane の id の形でない値は tmux の引数にしない (ページが session の名前や tmux のオプションを渡せないようにする)。
    func testAnIDThatIsNotAPaneIDIsRejected() throws {
        for id in ["12", "%25", "%2512a", "%2512%20-t%20x", "-t", "castle:1.0", "%25-1", ""] {
            XCTAssertNil(TmuxPaneJump.paneID(navigationType: .linkActivated, url: try XCTUnwrap(URL(string: "reply-browser://tmux-pane?id=\(id)"))), id)
        }
        XCTAssertNil(TmuxPaneJump.paneID(navigationType: .linkActivated, url: try XCTUnwrap(URL(string: "reply-browser://tmux-pane"))))
    }

    /// 最後に操作した端末を名指しして pane へ切り替え、その端末のプロセスの親を辿って見つけたアプリを前面に出す。
    func testJumpSwitchesTheLastUsedClientToThePaneAndActivatesTheTerminalApplication() {
        let recorder = Recorder()
        XCTAssertNil(
            makeJump(recorder: recorder, clients: "100\t500\t/dev/ttys001\n200\t600\t/dev/ttys002\n150\t700\t/dev/ttys003\n", parents: [600: 400, 400: 300, 300: 1])
                .jump(paneID: "%12")
        )

        XCTAssertEqual(recorder.commands, [
            ["/opt/homebrew/bin/tmux", "-u", "list-clients", "-F", "#{client_activity}\t#{client_pid}\t#{client_name}"],
            ["/opt/homebrew/bin/tmux", "-u", "switch-client", "-c", "/dev/ttys002", "-t", "%12"],
            ["/bin/ps", "-o", "ppid=", "-p", "600"],
            ["/bin/ps", "-o", "ppid=", "-p", "400"],
        ])
        XCTAssertEqual(recorder.activated, [600, 400, 300], "端末のプロセスから親へ辿り、最初に見つかった画面を持つアプリで止まる")
    }

    /// 探す場所の先頭に tmux が無ければ、次にある場所の tmux を使う。
    func testJumpUsesTheFirstInstalledTmux() {
        let recorder = Recorder()

        XCTAssertNil(makeJump(recorder: recorder, installed: ["/usr/local/bin/tmux", "/opt/local/bin/tmux"]).jump(paneID: "%1"))

        XCTAssertEqual(recorder.commands.first?.first, "/usr/local/bin/tmux")
    }

    /// tmux がどの場所にも無ければ、理由を返し、何も実行しない。
    func testJumpWithoutTmuxReportsItAndRunsNothing() {
        let recorder = Recorder()

        XCTAssertEqual(makeJump(recorder: recorder, installed: []).jump(paneID: "%1")?.hasPrefix("tmux が見つかりません"), true)
        XCTAssertEqual(recorder.commands, [])
        XCTAssertEqual(recorder.activated, [])
    }

    /// tmux に接続している端末が無ければ、理由を返し、切り替えない。
    func testJumpWithoutAnAttachedClientReportsItAndDoesNotSwitch() {
        let recorder = Recorder()

        XCTAssertEqual(makeJump(recorder: recorder, clients: "").jump(paneID: "%1"), "tmux に接続している端末がありません")
        XCTAssertEqual(recorder.commands.count, 1)
        XCTAssertEqual(recorder.activated, [])
    }

    /// pane がもう無ければ、tmux の出した理由を返し、端末のアプリを前面に出さない。
    func testJumpToAMissingPaneReportsTheReasonAndDoesNotActivateAnyApplication() {
        let recorder = Recorder()

        XCTAssertEqual(
            makeJump(recorder: recorder, switchResult: CommandResult(status: 1, output: "", errorOutput: "can't find pane: %99\n")).jump(paneID: "%99"),
            "tmux の pane %99 へ移れませんでした: can't find pane: %99"
        )
        XCTAssertEqual(recorder.activated, [])
    }

    /// 端末のプロセスの親を pid 1 の手前まで辿っても画面を持つアプリが無ければ、切り替えた後でその理由を返す。
    func testJumpThatFindsNoApplicationAmongTheAncestorsReportsIt() {
        let recorder = Recorder()

        XCTAssertEqual(makeJump(recorder: recorder, applications: []).jump(paneID: "%12"), "tmux の pane %12 へ移りましたが 端末のアプリを前面に出せませんでした")
        XCTAssertEqual(recorder.activated, [500, 400, 300], "pid 1 は調べない")
    }

    /// 時刻・pid が数でない行、欄の数が違う行、端末の名前が空の行は読み飛ばす。
    func testLastUsedClientSkipsLinesThatCannotBeRead() {
        let client = TmuxPaneJump.lastUsedClient(listing: "x\t1\t/dev/a\n300\t\t/dev/b\n100\t500\t/dev/ttys001\n999\t7\n998\t8\t\n")

        XCTAssertEqual(client?.pid, 500)
        XCTAssertEqual(client?.name, "/dev/ttys001")
    }

    /// WebKit がリンクを押した移動としなかった時は、pane へ移るリンクの URL でも扱わない。
    func testAPaneURLThatWasNotClickedIsNotAPaneLink() throws {
        for navigationType in [WKNavigationType.other, .reload, .formSubmitted, .backForward] {
            XCTAssertNil(TmuxPaneJump.paneID(navigationType: navigationType, url: try XCTUnwrap(URL(string: "reply-browser://tmux-pane?id=%2512"))))
        }
        XCTAssertNil(TmuxPaneJump.paneID(navigationType: .linkActivated, url: nil))
    }

    /// 親の pid を引けなくなったら、そこで辿るのをやめ、端末のアプリを前面に出せなかった理由を返す。
    func testJumpStopsClimbingWhenTheParentCannotBeRead() {
        let recorder = Recorder()

        XCTAssertEqual(
            makeJump(recorder: recorder, parents: [500: 400], applications: []).jump(paneID: "%12"),
            "tmux の pane %12 へ移りましたが 端末のアプリを前面に出せませんでした"
        )
        XCTAssertEqual(recorder.activated, [500, 400])
    }

    /// 最後に操作した時刻が同じ端末が複数あれば、先に出た方を返す。
    func testLastUsedClientOfATieIsTheFirstOne() {
        XCTAssertEqual(TmuxPaneJump.lastUsedClient(listing: "100\t500\t/dev/a\n100\t600\t/dev/b\n")?.name, "/dev/a")
    }

    /// 終わったコマンドは、終了コードと、標準出力・標準エラーの文を返す。
    func testRunProcessReturnsTheStatusAndTheOutputs() {
        XCTAssertEqual(
            TmuxPaneJump.runProcess(executable: "/bin/sh", arguments: ["-c", "echo out; echo err >&2; exit 3"], timeout: 10),
            CommandResult(status: 3, output: "out\n", errorOutput: "err\n")
        )
    }

    /// 待つ秒数を過ぎても終わらないコマンドは止め、終了コードを返さず、止めたことを標準エラーの文に書く (tmux が応答しない時にアプリが固まり続けない)。
    func testRunProcessStopsACommandThatDoesNotFinishInTime() {
        let started = Date()

        let result = TmuxPaneJump.runProcess(executable: "/bin/sleep", arguments: ["30"], timeout: 1)

        XCTAssertNil(result.status)
        XCTAssertEqual(result.errorOutput, "1 秒たっても終わらなかったため止めました")
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    /// SIGTERM を受けても終わらないコマンド (応答しないサーバーを待つ tmux のクライアントと同じ) も、待つ秒数を過ぎたら止めて戻る。
    func testRunProcessStopsACommandThatIgnoresSIGTERM() {
        let started = Date()

        XCTAssertEqual(
            TmuxPaneJump.runProcess(executable: "/bin/sh", arguments: ["-c", "trap '' TERM; echo out; sleep 30"], timeout: 1),
            CommandResult(status: nil, output: "", errorOutput: "1 秒たっても終わらなかったため止めました")
        )
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    /// シグナルで終わったコマンドは、終了コードを返さない。
    func testRunProcessOfACommandKilledByASignalHasNoStatus() {
        XCTAssertNil(TmuxPaneJump.runProcess(executable: "/bin/sh", arguments: ["-c", "kill -KILL $$"], timeout: 10).status)
    }

    /// 起動できないコマンドは、終了コードを返さず、理由を標準エラーの文に書く。
    func testRunProcessOfAMissingExecutableReportsIt() {
        let result = TmuxPaneJump.runProcess(executable: "/nonexistent/tmux", arguments: [], timeout: 1)

        XCTAssertNil(result.status)
        XCTAssertFalse(result.errorOutput.isEmpty)
    }

    /// 端末が 1 つも無い出力からは、端末を返さない。
    func testLastUsedClientOfAnEmptyListingIsNil() {
        XCTAssertNil(TmuxPaneJump.lastUsedClient(listing: ""))
    }
}
