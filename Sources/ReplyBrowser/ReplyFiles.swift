import Foundation

/// 質問ページ (HTML) と同じディレクトリに置く、返信のファイル・「タブを閉じた」印のファイル・返信欄に貼った画像のファイルの読み書きと、
/// ページを作る側が書く、返信を agent に届けたかを示すファイルの読み取り。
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
        /// ページを作る側が、返信を agent に届けられずに送り直している時に書く印。中身は owner に見せる理由の 1 行。
        case undelivered
        /// ページを作る側が、返信を agent に届けた時に書く印。中身は空。
        case delivered
    }

    /// ファイル名に入れる時刻の書式。数字の桁が固定で、名前の順が時刻の順になる。
    private static let timestampFormat = "yyyyMMdd-HHmmss-SSS"

    /// ファイル名に入れる時刻 (端末の時刻帯の `timestampFormat`)。名前の順が時刻の順になる。
    static func timestamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = timestampFormat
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
    static func writeImage(png: Data, html: URL, now: Date = Date()) throws -> URL {
        try write(png, kind: "image", fileExtension: "png", for: html, now: now)
    }

    /// ページに付いたファイルを、名前の順 (= 時刻の順) で返す。
    ///
    /// 名前の時刻の部分が `timestamp` の形 (同じ時刻の 2 つ目からは連番付き) でないファイルは返さない
    /// (名前が `<このページの名前>.<種類>-` で始まる別のページに付いたファイルを、このページのものとして数えないため)。
    static func files(_ kind: Kind, for html: URL) -> [URL] {
        let directory = html.deletingLastPathComponent()
        let prefix = namePrefix(kind: kind, html: html)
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
        latestTimestamp(kind: .closed, html: html, openedAt: openedAt) != nil
    }

    /// ページに付いた kind のファイルのうち、名前の時刻が `timestamp` の形の時刻 `openedAt` より後のファイルの、いちばん新しい時刻
    /// (`timestamp` の形。同じ時刻の 2 つ目からの連番は含めない)。無ければ nil。
    ///
    /// 名前の時刻の部分を文字列として比べる (`timestamp` の形は、文字列の順が時刻の順になる)。
    static func latestTimestamp(kind: Kind, html: URL, openedAt: String) -> String? {
        latestFile(kind: kind, html: html, openedAt: openedAt).map { timestamp(file: $0, kind: kind, html: html) }
    }

    /// `openedAt` (`timestamp` の形) より後に、ページを作る側が「返信を agent に届けられない」と書いていて、まだ届いていないなら、
    /// その理由 (`undelivered` のファイルの最初の 1 行。読めない・空の時は空文字) を返す。届いていないとみなさない時は nil を返す。
    ///
    /// いちばん新しい `undelivered` の時刻が、いちばん新しい `delivered` の時刻より後にある時に、届いていないとみなす
    /// (README「ファイルの決まり」)。2 つが同じ時刻の時は、どちらが後か分からないため、届いたものとして扱う。
    static func undeliveredReason(html: URL, openedAt: String) -> String? {
        guard let undelivered = latestFile(kind: .undelivered, html: html, openedAt: openedAt) else { return nil }
        if let deliveredAt = latestTimestamp(kind: .delivered, html: html, openedAt: openedAt),
           deliveredAt >= timestamp(file: undelivered, kind: .undelivered, html: html) {
            return nil
        }
        return (try? String(contentsOf: undelivered, encoding: .utf8))?
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).first
            // 理由が読めない・空の時も、届いていないことは owner に出すため、理由が無いことを空文字で表す。
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    /// ページに付いた kind のファイルのうち、名前の時刻が `openedAt` より後で、いちばん新しいもの。無ければ nil。
    ///
    /// `files` の名前の順ではなく、名前の時刻、同じ時刻なら連番 (無ければ 1) の数で比べる (名前の順では、連番 `-2` が
    /// 連番の無い 1 つ目より前に、`-10` が `-9` より前に並ぶため)。
    private static func latestFile(kind: Kind, html: URL, openedAt: String) -> URL? {
        files(kind, for: html)
            .filter { timestamp(file: $0, kind: kind, html: html) > openedAt }
            .max { order(file: $0, kind: kind, html: html) < order(file: $1, kind: kind, html: html) }
    }

    /// kind のファイル `file` の名前の時刻 (`timestamp` の形。同じ時刻の 2 つ目からの連番は含めない)。
    private static func timestamp(file: URL, kind: Kind, html: URL) -> String {
        String(time(file: file, kind: kind, html: html).prefix(timestampFormat.count))
    }

    /// kind のファイル `file` の、書かれた順の比べ方 (名前の時刻と、同じ時刻の何番目か)。
    private static func order(file: URL, kind: Kind, html: URL) -> Order {
        let time = time(file: file, kind: kind, html: html)
        return Order(timestamp: String(time.prefix(timestampFormat.count)), sequence: Int(time.dropFirst(timestampFormat.count + 1)) ?? 1)
    }

    /// 同じページの同じ種類のファイルが書かれた順。時刻が同じなら連番の数で比べる。
    private struct Order: Comparable {
        /// 名前の時刻 (`timestamp` の形)。
        let timestamp: String
        /// 同じ時刻の何番目か (連番の無い 1 つ目は 1)。
        let sequence: Int

        static func < (lhs: Order, rhs: Order) -> Bool {
            (lhs.timestamp, lhs.sequence) < (rhs.timestamp, rhs.sequence)
        }
    }

    /// kind のファイル `file` の名前の、時刻の部分 (`timestamp` の形と、同じ時刻の 2 つ目からの連番)。
    private static func time(file: URL, kind: Kind, html: URL) -> Substring {
        file.deletingPathExtension().lastPathComponent.dropFirst(namePrefix(kind: kind, html: html).count)
    }

    /// ページ html に付いた kind のファイルの名前の、時刻より前の部分 (`<HTML の拡張子を除いた名前>.<種類>-`)。
    private static func namePrefix(kind: Kind, html: URL) -> String {
        "\(stem(html)).\(kind.rawValue)-"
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
