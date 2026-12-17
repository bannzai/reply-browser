# Reply Browser

AI agent が作った HTML のページ (質問・計画) を開き、タブごとに返信を書いて返すための macOS アプリ。

- 開いているページがサイドバーに並ぶ (返信待ち・未送信の返信あり・返信済みが見分けられる)
- ページの下に返信欄があり、送信した返信は HTML と同じディレクトリにテキストファイルとして残る
- ページが答えをクリップボードへ書くと (html-plan の **Respond → Copy response** 等)、その答えが返信欄に入る
- タブを閉じると、閉じた印のファイルができる。agent はこのファイルを見て作業を再開できる
- アプリを終了しても、開いていたページと書きかけの返信は次の起動で戻る

## 使い方

```sh
open -a ReplyBrowser /path/to/question.html
```

1. ページを読み、ページの中で答えを選ぶ (答えをコピーするボタンがあれば押す)
2. 返信欄に返信を書く・直す
3. **送信して閉じる** (⇧⌘↩) を押す。送信だけなら **送信** (⌘↩)

質問が複数開いている時は、⇧⌘[ で前の質問、⇧⌘] で次の質問へ移る (端からは反対の端へ回る)。

ページを開くと、アプリが前面に出てそのページを表示する。アプリが前面にあってページを読んでいる時に届いたページは、一覧に並ぶだけで、表示しているページは変わらない。

## ファイルの決まり

`/dir/question.html` を開いた時、アプリは同じディレクトリに次のファイルを書く。時刻は端末の時刻帯の `yyyyMMdd-HHmmss-SSS` で、名前の順が時刻の順になる。

| ファイル | いつ | 中身 |
| --- | --- | --- |
| `question.reply-<時刻>.txt` | 返信を送信した時 (送信のたびに 1 つ) | 返信の文 (UTF-8) |
| `question.closed-<時刻>.txt` | タブを閉じた時 | 空 |

アプリの終了ではタブは閉じた扱いにならず、閉じた印も作らない。

agent の側は、ページを開く前の時刻を覚えておき、それより後の `closed` のファイルが出るまで待ってから、それより後の `reply` のファイルを読む。

### ほかの画面から同じページに返信する

開いているページの一覧は `~/Library/Application Support/ReplyBrowser/tabs.json` にある。ほかの画面 (Web の画面等) は、このファイルを読んで同じ一覧を出し、上の表と同じ名前のファイルを書いて返信・タブを閉じる操作を行える。アプリはこのファイルを書くだけで、ほかの画面が書き換えても読み直さない。

| `tabs` の要素のキー | 中身 |
| --- | --- |
| `id` | タブの ID (UUID) |
| `fileURL` | ページの HTML の `file://` の URL |
| `title` | サイドバーの名前 |
| `draft` | アプリの返信欄にある、まだ送信していない文 |
| `openedAt` | タブを開いた時刻 (上の表の時刻と同じ形) |

- `openedAt` より後の時刻の `closed` のファイルがあるページは、閉じたページとして扱う。アプリは 2 秒ごとに開いているページのディレクトリを見て、ほかの画面が閉じたページのタブを一覧から外し (閉じた印は足さない)、ほかの画面が送信した返信を返信の数に数える
- 閉じたページを開き直すと、新しいタブ (新しい `id` と `openedAt`) になる

## ページを作る側へ

- ページの `<title>` がサイドバーの名前になる
- `navigator.clipboard.writeText(文)` を呼ぶと、その文が返信欄に入る (OS のクリップボードにも入る)。返信欄が空か前に入れた文のままなら入れ替え、利用者が書き足していれば前に入れた文の部分だけを入れ替える
- ページの中の `http` / `https` のリンクは既定のブラウザで開く
- ページの中の `reply-browser://tmux-pane?id=<tmux の pane の id を URL の形にしたもの。%12 なら %2512>` のリンクを押すと、tmux に接続している端末のうち最後に操作したものをその pane (の session・window) へ切り替え、端末のアプリを前面に出す。質問した pane へ戻るために使う

## 入れ方

[Releases](https://github.com/bannzai/reply-browser/releases) の `ReplyBrowser.app.zip` を展開して `/Applications` に置く。

```sh
gh release download --repo bannzai/reply-browser --pattern ReplyBrowser.app.zip
ditto -x -k ReplyBrowser.app.zip /Applications
```

署名は ad-hoc で、Apple の公証は受けていない。ブラウザでダウンロードした時は、初回の起動で macOS が開くのを止める。

## 開発

- プロジェクトは [XcodeGen](https://github.com/yonaskolb/XcodeGen) の `project.yml` から作る (`make project`)
- テスト (`make test`) は GitHub Actions の `CI` で流す。PR では自動で流れないため、マージの前に `gh workflow run ci.yml --ref <ブランチ>` で起動する
- `v*` のタグを push すると、`Release` が Release ビルドを GitHub Releases に置く
