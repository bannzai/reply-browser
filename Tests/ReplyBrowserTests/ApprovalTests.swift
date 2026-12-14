import CryptoKit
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
    func sign(_ data: Data, reason: String) async throws -> Data {
        reasons.append(reason)
        await whileSigning()
        if denied { throw Denied() }
        return try key.signature(for: data).derRepresentation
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
        model.setDisplayedPage(DisplayedPage(html: html), for: id)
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
                ).data,
                as: UTF8.self
            ),
            "ReplyBrowser approval v1\npage-sha256 aa\nreply-file question.reply-20261214-101112-013.txt\n"
                + "reply-sha256 ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\n"
        )
    }

    func testOnlyPagesWithTheMetaElementRequireApproval() {
        XCTAssertTrue(DisplayedPage(html: html).requiresApproval)
        XCTAssertFalse(DisplayedPage(html: Data("<p>&lt;meta name=\"reply-browser-approval\"</p>".utf8)).requiresApproval)
    }

    func testApprovingWritesAReplyWhoseSignatureCoversThePageTheNameAndTheText() async throws {
        let (model, id, page) = try makeModel(draft: "許容して\nマージする")

        await model.approveAndClose(id)

        let reply = try XCTUnwrap(ReplyFiles.files(.reply, for: page).first)
        XCTAssertEqual(try String(contentsOf: reply, encoding: .utf8), "許容して\nマージする")
        let signed = try signature(of: reply)
        /// 書かれた署名が、渡したページ・ファイル名・返信の文に合えば true。
        func isValid(page: Data, name: String, reply: String) -> Bool {
            signer.key.publicKey.isValidSignature(
                signed,
                for: ApprovalStatement(pageSHA256: ApprovalStatement.sha256(page), replyFileName: name, reply: reply).data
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

        await model.approveAndClose(id)

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(), ["question.html", "state"])
        XCTAssertEqual(model.tabs.first?.draft, "許容する")
        XCTAssertNotNil(model.errorMessage)
        XCTAssertNil(model.signingTab, "断った後にもう一度押せる")
    }

    func testTextAddedDuringAuthenticationIsNotSignedAndStaysInTheDraft() async throws {
        let (model, id, page) = try makeModel(draft: "許容する")
        signer.whileSigning = { model.setDraft("許容する。ただし来週から", for: id) }

        await model.approveAndClose(id)

        XCTAssertEqual(
            try ReplyFiles.files(.reply, for: page).map { try String(contentsOf: $0, encoding: .utf8) }, ["許容する"]
        )
        XCTAssertEqual(model.tabs.first?.draft, "許容する。ただし来週から")
    }

    func testAPageThatIsNotShownYetCannotBeApproved() async throws {
        let (model, id, page) = try makeModel(draft: "許容する")
        model.setDisplayedPage(nil, for: id)

        await model.approveAndClose(id)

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
