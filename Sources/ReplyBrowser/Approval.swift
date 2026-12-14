import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// owner が承認として送る返信の、署名の対象。ページ・返信のファイル名・返信の文のどれが変わっても署名は合わなくなる。
///
/// 署名を確かめる側 (castle の `owner-question verify`) は、手元のファイルから同じ文を組み立てて照合する。文の形は README の「承認の署名」。
struct ApprovalStatement: Equatable {
    /// 画面に表示したページの HTML の SHA-256 (16 進)。
    let pageSHA256: String
    /// 返信のファイルの名前 (時刻を含む)。
    let replyFileName: String
    /// 返信の文 (UTF-8) の SHA-256 (16 進)。
    let replySHA256: String

    /// 返信の文から SHA-256 を求めて作る。呼ぶ側が文とハッシュの組を間違えないよう、ハッシュを受け取る形は置かない。
    init(pageSHA256: String, replyFileName: String, reply: String) {
        self.pageSHA256 = pageSHA256
        self.replyFileName = replyFileName
        self.replySHA256 = Self.sha256(bytes: Data(reply.utf8))
    }

    /// 署名するバイト列。
    var signedBytes: Data {
        Data("""
        ReplyBrowser approval v1
        page-sha256 \(pageSHA256)
        reply-file \(replyFileName)
        reply-sha256 \(replySHA256)

        """.utf8)
    }

    /// データの SHA-256 を小文字の 16 進で返す。
    static func sha256(bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

/// 画面に表示しているページの、承認に関わる内容。
struct DisplayedPage: Equatable {
    /// 表示した HTML の SHA-256 (16 進)。
    let sha256: String
    /// ページが承認の署名を求めているか (`<meta name="reply-browser-approval" ...>` の要素がある)。
    let requiresApproval: Bool
}

/// 承認の署名を作るもの。テストは、人の認証の要らない鍵に差し替える。
protocol ApprovalSigner: Sendable {
    /// 署名 (DER) を返す。owner が認証しなければ throw する。
    /// - Parameter reason: 認証の確認に出す、何を承認するかの文。
    func sign(statement: ApprovalStatement, reason: String) async throws -> Data
}

/// 承認の署名を作れなかった理由。
enum ApprovalError: LocalizedError {
    /// この Mac に Secure Enclave が無い。
    case secureEnclaveUnavailable
    /// 認証の要る鍵の条件を作れなかった。値は OS のエラー。
    case accessControl(CFError?)
    /// 公開鍵を登録できなかった (管理者の認証を断られた等)。値は osascript の標準エラー。
    case registration(String)

    /// 画面に出す失敗の文。
    var errorDescription: String? {
        switch self {
        case .secureEnclaveUnavailable: "この Mac には Secure Enclave がありません"
        case .accessControl(let error): "承認の鍵を作れませんでした: \(String(describing: error))"
        case .registration(let message): "承認の鍵を登録できませんでした: \(message)"
        }
    }
}

/// Secure Enclave の鍵で署名する。署名のたびに owner の Touch ID (か、ログインのパスワード) が要る。
///
/// 返信のファイルと同じ権限で動く agent は、アプリの画面を操作することも、鍵のファイルを読み書きすることもできる。それでも署名を作れないのは、
/// 認証を Secure Enclave が求めるため (`.userPresence` の条件。
/// 出典: https://developer.apple.com/documentation/security/secaccesscontrolcreateflags/userpresence )。
/// 公開鍵を管理者しか書けない場所に登録するのは、agent が自分で作った鍵の公開鍵に入れ替えて、自分の署名を通すことを防ぐため。
struct SecureEnclaveApprovalSigner: ApprovalSigner {
    /// 鍵の参照 (Secure Enclave の外では使えない形に包まれたデータ) を置くファイル。
    let keyFile: URL
    /// 登録した公開鍵 (PEM)。`owner-question verify` が既定の場所を読む。
    var registeredKeyFile = URL(fileURLWithPath: "/Library/Application Support/ReplyBrowser/approval-public-key.pem")
    /// 公開鍵 (PEM) を `registeredKeyFile` に登録する処理。テストは、管理者の認証の要らないものに差し替える。
    var register: @Sendable (_ pem: String, _ file: URL) throws -> Void = Self.registerAsAdministrator

    /// 登録済みの鍵が無ければ作って登録してから、owner の認証を求めて署名する。
    func sign(statement: ApprovalStatement, reason: String) async throws -> Data {
        // 認証の確認が出ている間は署名の呼び出しが戻らないため、画面のスレッドで待たない。
        try await Task.detached(priority: .userInitiated) {
            guard SecureEnclave.isAvailable else { throw ApprovalError.secureEnclaveUnavailable }
            let context = LAContext()
            context.localizedReason = reason
            return try registeredKey(context: context).signature(for: statement.signedBytes).derRepresentation
        }.value
    }

    /// 公開鍵が登録済みの鍵を返す。無ければ、使うたびに認証の要る鍵をその場で作って登録する。
    ///
    /// `keyFile` から読んだ鍵は、登録済みの公開鍵と合う時だけ使い、登録には回さない。`keyFile` は agent も書けるため、
    /// 認証の要らない鍵を先に置かれた時にそれを登録すると、agent がその鍵で署名できてしまう。
    func registeredKey(context: LAContext) throws -> SecureEnclave.P256.Signing.PrivateKey {
        if let saved = try? Data(contentsOf: keyFile),
           let key = try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: saved, authenticationContext: context),
           (try? P256.Signing.PublicKey(pemRepresentation: String(contentsOf: registeredKeyFile, encoding: .utf8)))?.rawRepresentation
               == key.publicKey.rawRepresentation {
            return key
        }
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], &error
        ) else {
            throw ApprovalError.accessControl(error?.takeRetainedValue())
        }
        let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access, authenticationContext: context)
        try register(key.publicKey.pemRepresentation, registeredKeyFile)
        try FileManager.default.createDirectory(at: keyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try key.dataRepresentation.write(to: keyFile, options: .atomic)
        return key
    }

    /// 管理者の認証を求めて公開鍵を登録する。断られた時は throw する。
    @Sendable private static func registerAsAdministrator(pem: String, file: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = [
            "-e", "on run argv",
            "-e", "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges",
            "-e", "end run",
            registrationCommand(pem: pem, file: file),
            FileManager.default.fileExists(atPath: file.path)
                ? "Reply Browser が、登録済みの承認の鍵を新しい鍵に入れ替えます。承認のページで送信した時だけ許可してください。"
                : "Reply Browser が、あなたの承認を確かめるための鍵をこの Mac に登録します。承認のページで送信した時だけ許可してください。",
        ]
        let errorPipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errorPipe
        try process.run()
        let message = String(decoding: errorPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ApprovalError.registration(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// 公開鍵を、実行した利用者だけが書けるファイルとして置くシェルのコマンド (管理者として実行する)。
    static func registrationCommand(pem: String, file: URL) -> String {
        """
        umask 022 && /bin/mkdir -p '\(file.deletingLastPathComponent().path)' && /usr/bin/printf '%s\\n' \
        \(pem.split(whereSeparator: \.isNewline).map { "'\($0)'" }.joined(separator: " ")) > '\(file.path)'
        """
    }
}
