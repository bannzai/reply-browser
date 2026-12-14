import CryptoKit
import LocalAuthentication
import WebKit
import XCTest
@testable import ReplyBrowser

/// 人の認証の要らない鍵で署名する。認証を断られた時は `denied` を true にして表す。
final class SoftwareSigner: ApprovalSigner, @unchecked Sendable {
    /// owner が認証を断ったこと。
    struct Denied: Error {}

    /// 署名に使う鍵。テストは公開鍵で署名を確かめる。
    let key = P256.Signing.PrivateKey()
    /// true なら認証を断られた扱いにする。
    var denied = false
    /// 署名している間 (owner が認証の確認を見ている間) に起きることを差し込む。
    var whileSigning: @MainActor () -> Void = {}
    /// 認証の確認に出した文を、求めた順に並べたもの。
    private(set) var reasons: [String] = []

    /// `whileSigning` を実行してから署名を返す。`denied` なら `Denied` を投げる。
    func sign(statement: ApprovalStatement, reason: String) async throws -> Data {
        reasons.append(reason)
        await whileSigning()
        if denied { throw Denied() }
        return try key.signature(for: statement.signedBytes).derRepresentation
    }
}

@MainActor
final class ApprovalTests: XCTestCase {
    /// テストごとに作り、終わったら消すディレクトリ。
    private var root: URL!
    /// モデルに渡す署名の代役。
    private let signer = SoftwareSigner()
    /// 承認を求めるページの HTML。
    private let html = Data("<head><meta name=\"reply-browser-approval\" content=\"0123\"></head>".utf8)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    /// 承認を求めるページを開いて表示し終え、返信欄に文を入れた状態のモデル。
    private func makeModel(draft: String) throws -> (AppModel, QuestionTab.ID, URL) {
        let page = root.appendingPathComponent("question.html")
        try html.write(to: page)
        let model = AppModel(stateDirectory: root.appendingPathComponent("state"), signer: signer)
        model.open(page)
        let id = try XCTUnwrap(model.selection)
        model.setDisplayedPage(page: DisplayedPage(sha256: ApprovalStatement.sha256(bytes: html), requiresApproval: true), tabID: id)
        model.setDraft(draft, for: id)
        return (model, id, page)
    }

    /// 返信のファイルに付いた署名を読む。署名のファイルが無ければ throw する。
    private func signature(of reply: URL) throws -> P256.Signing.ECDSASignature {
        try P256.Signing.ECDSASignature(derRepresentation: Data(contentsOf: reply.deletingPathExtension().appendingPathExtension("sig")))
    }

    /// castle の `owner-question verify` が組み立てる文と 1 バイトも違わないこと。期待値は README の形を手で書いたもの。
    func testStatementHasTheDocumentedForm() {
        XCTAssertEqual(
            String(
                decoding: ApprovalStatement(
                    pageSHA256: "aa", replyFileName: "question.reply-20261214-101112-013.txt", reply: "abc"
                ).signedBytes,
                as: UTF8.self
            ),
            "ReplyBrowser approval v1\npage-sha256 aa\nreply-file question.reply-20261214-101112-013.txt\n"
                + "reply-sha256 ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\n"
        )
    }

    /// HTML を WKWebView で表示し、アプリが覚えた内容を返す。10 秒で覚えなければ失敗にする。
    private func displayed(source: String) async throws -> DisplayedPage {
        let page = root.appendingPathComponent("\(UUID().uuidString).html")
        try Data(source.utf8).write(to: page)
        let model = AppModel(stateDirectory: root.appendingPathComponent("state"), signer: signer)
        model.open(page)
        let tab = try XCTUnwrap(model.tabs.first { $0.id == model.selection })
        let coordinator = WebPage.Coordinator(tab: tab, model: model, reloadCount: 0)
        let webView = WKWebView(frame: .zero)
        webView.navigationDelegate = coordinator
        webView.loadFileURL(tab.fileURL, allowingReadAccessTo: root)
        for _ in 0..<100 where model.displayedPages[tab.id] == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        return try XCTUnwrap(model.displayedPages[tab.id], source)
    }

    func testOnlyAMetaElementRequestsApproval() async throws {
        let meta = "<meta name=\"reply-browser-approval\" content=\"0123\">"
        for source in ["<head>\(meta)</head>", "<!doctype html>\(meta)<p>a</p>", "<head><META content='1' name='reply-browser-approval'></head>"] {
            let page = try await displayed(source: source)
            XCTAssertTrue(page.requiresApproval, source)
            XCTAssertEqual(page.sha256, ApprovalStatement.sha256(bytes: Data(source.utf8)))
        }
        for source in ["<p>a</p>", "<!-- \(meta) --><p>a</p>", "<script>const a = '\(meta)'</script>"] {
            let requiresApproval = try await displayed(source: source).requiresApproval
            XCTAssertFalse(requiresApproval, source)
        }
    }

    /// agent が、認証の要らない鍵を鍵のファイルに先に置いても、その鍵は登録されず、署名にも使われないこと。
    func testAPlantedKeyIsNeitherRegisteredNorUsed() throws {
        try XCTSkipUnless(SecureEnclave.isAvailable, "Secure Enclave の無い Mac では鍵を作れない")
        let planted = try SecureEnclave.P256.Signing.PrivateKey()
        let keyFile = root.appendingPathComponent("approval-key")
        try planted.dataRepresentation.write(to: keyFile)
        let registeredKeyFile = root.appendingPathComponent("approval-public-key.pem")
        let enclave = SecureEnclaveApprovalSigner(
            keyFile: keyFile, registeredKeyFile: registeredKeyFile,
            register: { pem, file in try Data(pem.utf8).write(to: file, options: .withoutOverwriting) }
        )
        let context = LAContext()
        context.interactionNotAllowed = true

        let key = try enclave.registeredKey(context: context)

        XCTAssertNotEqual(key.publicKey.rawRepresentation, planted.publicKey.rawRepresentation)
        XCTAssertEqual(try String(contentsOf: registeredKeyFile, encoding: .utf8), key.publicKey.pemRepresentation)
        XCTAssertThrowsError(try key.signature(for: Data("a".utf8)), "認証なしでは署名できない")
        // 2 回目は同じ鍵を使い、登録し直さない (登録し直すと withoutOverwriting で失敗する)。
        XCTAssertEqual(try enclave.registeredKey(context: context).publicKey.rawRepresentation, key.publicKey.rawRepresentation)
    }

    func testADeniedRegistrationDoesNotSaveTheKey() throws {
        try XCTSkipUnless(SecureEnclave.isAvailable, "Secure Enclave の無い Mac では鍵を作れない")
        let keyFile = root.appendingPathComponent("approval-key")

        XCTAssertThrowsError(
            try SecureEnclaveApprovalSigner(
                keyFile: keyFile, registeredKeyFile: root.appendingPathComponent("approval-public-key.pem"),
                register: { _, _ in throw SoftwareSigner.Denied() }
            ).registeredKey(context: LAContext())
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: keyFile.path))
    }

    func testApprovingWritesAReplyWhoseSignatureCoversThePageTheNameAndTheText() async throws {
        let (model, id, page) = try makeModel(draft: "許容して\nマージする")

        await model.approveAndClose(tabID: id)

        let reply = try XCTUnwrap(ReplyFiles.files(.reply, for: page).first)
        XCTAssertEqual(try String(contentsOf: reply, encoding: .utf8), "許容して\nマージする")
        let signed = try signature(of: reply)
        /// 書かれた署名が、渡したページ・ファイル名・返信の文に合えば true。
        func isValid(page: Data, name: String, reply: String) -> Bool {
            signer.key.publicKey.isValidSignature(
                signed,
                for: ApprovalStatement(pageSHA256: ApprovalStatement.sha256(bytes: page), replyFileName: name, reply: reply).signedBytes
            )
        }
        XCTAssertTrue(isValid(page: html, name: reply.lastPathComponent, reply: "許容して\nマージする"))
        XCTAssertFalse(isValid(page: Data("other".utf8), name: reply.lastPathComponent, reply: "許容して\nマージする"))
        XCTAssertFalse(isValid(page: html, name: "question.reply-20990101-000000-000.txt", reply: "許容して\nマージする"))
        XCTAssertFalse(isValid(page: html, name: reply.lastPathComponent, reply: "まだ進めない"))
        XCTAssertEqual(model.tabs, [], "承認として送信するとタブを閉じる")
        XCTAssertEqual(ReplyFiles.files(.closed, for: page).count, 1)
        let reason = try XCTUnwrap(signer.reasons.first)
        XCTAssertTrue(reason.contains("許容して マージする"), "認証の確認に返信の文が出る: \(reason)")
    }

    func testDeniedAuthenticationWritesNothingAndKeepsTheDraft() async throws {
        let (model, id, _) = try makeModel(draft: "許容する")
        signer.denied = true

        await model.approveAndClose(tabID: id)

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(), ["question.html", "state"])
        XCTAssertEqual(model.tabs.first?.draft, "許容する")
        XCTAssertNotNil(model.errorMessage)
        XCTAssertNil(model.signingTab, "断った後にもう一度押せる")
    }

    /// 認証を待つ間に返信かページが変わったら、owner が認証の時に見た内容と違うため、何も書かない。
    func testChangesDuringAuthenticationWriteNothing() async throws {
        let (model, id, page) = try makeModel(draft: "許容する")
        for change in [
            { model.setDisplayedPage(page: DisplayedPage(sha256: "other", requiresApproval: true), tabID: id) },
            { model.setDraft("許容する。ただし来週から", for: id) },
        ] {
            signer.whileSigning = change
            await model.approveAndClose(tabID: id)
            XCTAssertEqual(ReplyFiles.files(.reply, for: page), [])
            XCTAssertNotNil(model.errorMessage)
            model.errorMessage = nil
        }
        XCTAssertEqual(signer.reasons.count, 2)
        XCTAssertEqual(model.tabs.first?.draft, "許容する。ただし来週から")
    }

    func testClosingTheTabDuringAuthenticationWritesNoReply() async throws {
        let (model, id, page) = try makeModel(draft: "許容する")
        signer.whileSigning = { model.close(id) }

        await model.approveAndClose(tabID: id)

        XCTAssertEqual(ReplyFiles.files(.reply, for: page), [])
        XCTAssertEqual(ReplyFiles.files(.closed, for: page).count, 1)
    }

    func testAPageThatIsNotShownYetCannotBeApproved() async throws {
        let (model, id, page) = try makeModel(draft: "許容する")
        model.setDisplayedPage(page: nil, tabID: id)

        await model.approveAndClose(tabID: id)

        XCTAssertEqual(ReplyFiles.files(.reply, for: page), [])
        XCTAssertEqual(signer.reasons, [])
    }

    func testPlainSendWritesNoSignature() throws {
        let (model, id, page) = try makeModel(draft: "許容する")

        XCTAssertTrue(model.send(id))

        XCTAssertEqual(ReplyFiles.files(.reply, for: page).count, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".sig") }, [])
    }

    /// 登録のコマンドを管理者でない利用者で実行し、公開鍵がそのまま読め、ほかの利用者が書けないファイルになることを確かめる。
    func testRegistrationCommandWritesThePublicKey() throws {
        let file = root.appendingPathComponent("Application Support/ReplyBrowser/approval-public-key.pem")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", SecureEnclaveApprovalSigner.registrationCommand(pem: signer.key.publicKey.pemRepresentation, file: file)]
        try process.run()
        process.waitUntilExit()

        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(
            try P256.Signing.PublicKey(pemRepresentation: String(contentsOf: file, encoding: .utf8)).rawRepresentation,
            signer.key.publicKey.rawRepresentation
        )
        for path in [file.path, file.deletingLastPathComponent().path] {
            XCTAssertEqual(
                try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int) & 0o022, 0, path
            )
        }
    }
}
