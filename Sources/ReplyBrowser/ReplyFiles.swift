import Foundation

/// 質問ページ (HTML) と同じディレクトリに置く、返信のファイルと「タブを閉じた」印のファイルの読み書き。
///
/// ファイル名は `<HTML の拡張子を除いた名前>.<種類>-<時刻>.txt` で、質問した側 (agent) はこの名前を見て
/// 返信の有無とタブが閉じられたことを知る。名前の形は README の「ファイルの決まり」と同じ。
enum ReplyFiles {
    /// ファイルの種類。rawValue がファイル名の中の語になる。
    enum Kind: String {
        /// owner が送信した返信。本文がファイルの中身になる。
        case reply
        /// タブを閉じた印。中身は空。
        case closed
    }

    /// ファイル名に入れる時刻 (端末の時刻帯の `yyyyMMdd-HHmmss-SSS`)。名前の順が時刻の順になる。
    static func timestamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return formatter.string(from: date)
    }

    /// 返信を新しいファイルに書き、書いたファイルを返す。
    ///
    /// 冪等にしない: 送信のたびに別のファイルを作る (同じ文を 2 回送った時も 2 件の返信として残すため)。
    @discardableResult
    static func writeReply(_ text: String, for html: URL, now: Date = Date()) throws -> URL {
        try write(Data(text.utf8), kind: .reply, for: html, now: now)
    }

    /// 今の時刻の名前で、まだ無い返信のファイルを返す (作らない)。署名がファイル名を含むため、書く前に名前を決める時に使う。
    static func unusedReplyFile(for html: URL, now: Date = Date()) -> URL {
        var attempt = 1
        while true {
            let url = file(kind: .reply, for: html, now: now, attempt: attempt)
            if !FileManager.default.fileExists(atPath: url.path) { return url }
            attempt += 1
        }
    }

    /// 返信と、その署名のファイル (返信の名前の `.txt` を `.sig` に替えた名前。中身は DER の署名) を書く。
    ///
    /// 返信のファイルを見つけた側がすぐ署名を読めるよう、署名を先に書く。
    static func writeSignedReply(_ text: String, signature: Data, to reply: URL) throws {
        try signature.write(to: reply.deletingPathExtension().appendingPathExtension("sig"), options: .atomic)
        try Data(text.utf8).write(to: reply, options: .withoutOverwriting)
    }

    /// タブを閉じた印のファイルを作り、作ったファイルを返す。
    ///
    /// 冪等にしない: 同じページを開き直して閉じた時に、閉じた回ごとの印を残すため。
    @discardableResult
    static func writeClosedMarker(for html: URL, now: Date = Date()) throws -> URL {
        try write(Data(), kind: .closed, for: html, now: now)
    }

    /// ページに付いたファイルを、名前の順 (= 時刻の順) で返す。
    static func files(_ kind: Kind, for html: URL) -> [URL] {
        let directory = html.deletingLastPathComponent()
        let prefix = "\(stem(html)).\(kind.rawValue)-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names
            .filter { $0.hasPrefix(prefix) && $0.hasSuffix(".txt") }
            .sorted()
            .map { directory.appendingPathComponent($0) }
    }

    private static func stem(_ html: URL) -> String {
        html.deletingPathExtension().lastPathComponent
    }

    /// 同じ時刻の `attempt` 番目のファイル。2 番目からは名前に連番が付く。
    private static func file(kind: Kind, for html: URL, now: Date, attempt: Int) -> URL {
        let base = "\(stem(html)).\(kind.rawValue)-\(timestamp(now))"
        let name = attempt == 1 ? "\(base).txt" : "\(base)-\(attempt).txt"
        return html.deletingLastPathComponent().appendingPathComponent(name)
    }

    private static func write(_ data: Data, kind: Kind, for html: URL, now: Date) throws -> URL {
        var attempt = 1
        while true {
            let url = file(kind: kind, for: html, now: now, attempt: attempt)
            do {
                try data.write(to: url, options: .withoutOverwriting)
                return url
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                attempt += 1
            }
        }
    }
}
