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
                switch arguments.first {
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

    func testAPaneLinkGivesThePaneID() throws {
        XCTAssertEqual(TmuxPaneJump.paneID(from: try XCTUnwrap(URL(string: "reply-browser://tmux-pane?id=%2512"))), "%12")
    }

    func testALinkOfAnotherSchemeOrHostIsNotAPaneLink() throws {
        XCTAssertNil(TmuxPaneJump.paneID(from: try XCTUnwrap(URL(string: "https://tmux-pane?id=%2512"))))
        XCTAssertNil(TmuxPaneJump.paneID(from: try XCTUnwrap(URL(string: "reply-browser://other?id=%2512"))))
        XCTAssertNil(TmuxPaneJump.paneID(from: try XCTUnwrap(URL(string: "file:///tmp/question.html?id=%2512"))))
    }

    /// pane の id の形でない値は tmux の引数にしない (ページが session の名前や tmux のオプションを渡せないようにする)。
    func testAnIDThatIsNotAPaneIDIsRejected() throws {
        for id in ["12", "%25", "%2512a", "%2512%20-t%20x", "-t", "castle:1.0", "%25-1", ""] {
            XCTAssertNil(TmuxPaneJump.paneID(from: try XCTUnwrap(URL(string: "reply-browser://tmux-pane?id=\(id)"))), id)
        }
        XCTAssertNil(TmuxPaneJump.paneID(from: try XCTUnwrap(URL(string: "reply-browser://tmux-pane"))))
    }

    func testJumpSwitchesTheLastUsedClientToThePaneAndActivatesTheTerminalApplication() {
        let recorder = Recorder()
        XCTAssertNil(
            makeJump(recorder: recorder, clients: "100\t500\t/dev/ttys001\n200\t600\t/dev/ttys002\n150\t700\t/dev/ttys003\n", parents: [600: 400, 400: 300, 300: 1])
                .jump(to: "%12")
        )

        XCTAssertEqual(recorder.commands, [
            ["/opt/homebrew/bin/tmux", "list-clients", "-F", "#{client_activity}\t#{client_pid}\t#{client_name}"],
            ["/opt/homebrew/bin/tmux", "switch-client", "-c", "/dev/ttys002", "-t", "%12"],
            ["/bin/ps", "-o", "ppid=", "-p", "600"],
            ["/bin/ps", "-o", "ppid=", "-p", "400"],
        ])
        XCTAssertEqual(recorder.activated, [600, 400, 300], "端末のプロセスから親へ辿り、最初に見つかった画面を持つアプリで止まる")
    }

    func testJumpUsesTheFirstInstalledTmux() {
        let recorder = Recorder()

        XCTAssertNil(makeJump(recorder: recorder, installed: ["/usr/local/bin/tmux", "/opt/local/bin/tmux"]).jump(to: "%1"))

        XCTAssertEqual(recorder.commands.first?.first, "/usr/local/bin/tmux")
    }

    func testJumpWithoutTmuxReportsItAndRunsNothing() {
        let recorder = Recorder()

        XCTAssertEqual(makeJump(recorder: recorder, installed: []).jump(to: "%1")?.hasPrefix("tmux が見つかりません"), true)
        XCTAssertEqual(recorder.commands, [])
        XCTAssertEqual(recorder.activated, [])
    }

    func testJumpWithoutAnAttachedClientReportsItAndDoesNotSwitch() {
        let recorder = Recorder()

        XCTAssertEqual(makeJump(recorder: recorder, clients: "").jump(to: "%1"), "tmux に接続している端末がありません")
        XCTAssertEqual(recorder.commands.count, 1)
        XCTAssertEqual(recorder.activated, [])
    }

    func testJumpToAMissingPaneReportsTheReasonAndDoesNotActivateAnyApplication() {
        let recorder = Recorder()

        XCTAssertEqual(
            makeJump(recorder: recorder, switchResult: CommandResult(status: 1, output: "", errorOutput: "can't find pane: %99\n")).jump(to: "%99"),
            "tmux の pane %99 へ移れませんでした: can't find pane: %99"
        )
        XCTAssertEqual(recorder.activated, [])
    }

    func testJumpThatFindsNoApplicationAmongTheAncestorsReportsIt() {
        let recorder = Recorder()

        XCTAssertEqual(makeJump(recorder: recorder, applications: []).jump(to: "%12"), "tmux の pane %12 へ移りましたが 端末のアプリを前面に出せませんでした")
        XCTAssertEqual(recorder.activated, [500, 400, 300], "pid 1 は調べない")
    }

    func testLastUsedClientSkipsLinesThatCannotBeRead() {
        let client = TmuxPaneJump.lastUsedClient(in: "x\t1\t/dev/a\n300\t\t/dev/b\n100\t500\t/dev/ttys001\n999\t7\n")

        XCTAssertEqual(client?.pid, 500)
        XCTAssertEqual(client?.name, "/dev/ttys001")
    }

    func testLastUsedClientOfAnEmptyListingIsNil() {
        XCTAssertNil(TmuxPaneJump.lastUsedClient(in: ""))
    }
}
