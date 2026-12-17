import Foundation

/// 質問ページ (HTML) と同じディレクトリに置く、返信のファイル・「タブを閉じた」印のファイル・返信欄に貼った画像のファイルの読み書き。
///
/// ファイル名は `<HTML の拡張子を除いた名前>.<種類>-<時刻>.<拡張子>` で、質問した側 (agent) はこの名前を見て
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
        try write(Data(text.utf8), kind: Kind.reply.rawValue, fileExtension: "txt", for: html, now: now)
    }

    /// タブを閉じた印のファイルを作り、作ったファイルを返す。
    ///
    /// 冪等にしない: 同じページを開き直して閉じた時に、閉じた回ごとの印を残すため。
    @discardableResult
    static func writeClosedMarker(for html: URL, now: Date = Date()) throws -> URL {
        try write(Data(), kind: Kind.closed.rawValue, fileExtension: "txt", for: html, now: now)
    }

    /// owner が返信欄に貼った画像 (PNG) を新しいファイル `<HTML の名前>.image-<時刻>.png` に書き、書いたファイルを返す。
    ///
    /// 冪等にしない: 貼るたびに別のファイルを作る (同じ画像を 2 回貼った時も、返信の文に入れた 2 つのパスがそれぞれ開けるようにするため)。
    @discardableResult
    static func writeImage(_ png: Data, for html: URL, now: Date = Date()) throws -> URL {
        try write(png, kind: "image", fileExtension: "png", for: html, now: now)
    }

    /// ページに付いたファイルを、名前の順 (= 時刻の順) で返す。
    ///
    /// 名前の時刻の部分が `timestamp` の形 (同じ時刻の 2 つ目からは連番付き) でないファイルは返さない
    /// (名前が `<このページの名前>.<種類>-` で始まる別のページに付いたファイルを、このページのものとして数えないため)。
    static func files(_ kind: Kind, for html: URL) -> [URL] {
        let directory = html.deletingLastPathComponent()
        let prefix = "\(stem(html)).\(kind.rawValue)-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names
            .filter {
                $0.hasPrefix(prefix)
                    && $0.dropFirst(prefix.count)
                    .range(of: #"^\d{8}-\d{6}-\d{3}(-\d+)?\.txt$"#, options: .regularExpression) != nil
            }
            .sorted()
            .map { directory.appendingPathComponent($0) }
    }

    /// ページに、`timestamp` の形の時刻 `openedAt` より後の閉じた印があるか。
    ///
    /// 閉じた印の名前の時刻の部分を文字列として比べる (`timestamp` の形は、文字列の順が時刻の順になる)。
    /// 同じ時刻の 2 つ目からの印に付く連番は比べない。
    static func isClosed(html: URL, openedAt: String) -> Bool {
        let prefix = "\(stem(html)).\(Kind.closed.rawValue)-"
        return files(.closed, for: html).contains { marker in
            marker.lastPathComponent.dropFirst(prefix.count).prefix(openedAt.count) > openedAt
        }
    }

    private static func stem(_ html: URL) -> String {
        html.deletingPathExtension().lastPathComponent
    }

    /// `<HTML の名前>.<kind>-<時刻>.<fileExtension>` を新しく作る。同じ時刻の名前が既にあれば連番を足す。
    private static func write(_ data: Data, kind: String, fileExtension: String, for html: URL, now: Date) throws -> URL {
        let directory = html.deletingLastPathComponent()
        let base = "\(stem(html)).\(kind)-\(timestamp(now))"
        var attempt = 1
        while true {
            let url = directory.appendingPathComponent(attempt == 1 ? "\(base).\(fileExtension)" : "\(base)-\(attempt).\(fileExtension)")
            do {
                try data.write(to: url, options: .withoutOverwriting)
                return url
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                attempt += 1
            }
        }
    }
}
