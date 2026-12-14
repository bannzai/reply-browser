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

## ファイルの決まり

`/dir/question.html` を開いた時、アプリは同じディレクトリに次のファイルを書く。時刻は端末の時刻帯の `yyyyMMdd-HHmmss-SSS` で、名前の順が時刻の順になる。

| ファイル | いつ | 中身 |
| --- | --- | --- |
| `question.reply-<時刻>.txt` | 返信を送信した時 (送信のたびに 1 つ) | 返信の文 (UTF-8) |
| `question.reply-<時刻>.sig` | 返信を承認として送信した時 | 同じ時刻の返信の署名 (下の「承認の署名」) |
| `question.closed-<時刻>.txt` | タブを閉じた時 | 空 |

アプリの終了ではタブは閉じた扱いにならず、閉じた印も作らない。

agent の側は、ページを開く前の時刻を覚えておき、それより後の `closed` のファイルが出るまで待ってから、それより後の `reply` のファイルを読む。

## 承認の署名

返信のファイルは、同じ利用者の権限で動くプログラムなら誰でも作れる。費用や削除のように、利用者本人が答えたことを確かめたい質問では、ページの `<head>` に次の要素を置く。`content` には質問ごとに違う値を入れる (前の質問への承認を使い回せないようにするため)。

```html
<meta name="reply-browser-approval" content="質問ごとに違う値">
```

このページでは、送信のボタンが **承認として送信して閉じる** に変わる。押すと Touch ID (無い時はログインのパスワード) を求め、認証された時だけ返信と署名を書く。**承認せずに送信** は、今までどおり署名の無い返信を書く。

- 署名は Secure Enclave の P-256 の鍵による ECDSA (SHA-256、DER)。使うたびに認証が要る
- 公開鍵 (PEM) は `/Library/Application Support/ReplyBrowser/approval-public-key.pem` に置く。初めて承認する時に、管理者の認証を求めて登録する。管理者だけが書ける場所なので、管理者の認証なしに別の鍵へ入れ替えられない。登録するのはアプリがその場で作った鍵だけで、ファイルに置いてあった鍵は登録しない
- 署名の対象は次の 4 行 (UTF-8。各行の終わりに LF)。ページの SHA-256 は、画面に表示した時の HTML のもの

```text
ReplyBrowser approval v1
page-sha256 <HTML の SHA-256>
reply-file <返信のファイルの名前>
reply-sha256 <返信の文の SHA-256>
```

確かめる側は、公開鍵のファイルの所有者が root で、ほかの利用者が書けないことも確かめる。身に覚えの無い時に出た認証の確認は、許可しない。

## ページを作る側へ

- ページの `<title>` がサイドバーの名前になる
- `navigator.clipboard.writeText(文)` を呼ぶと、その文が返信欄に入る (OS のクリップボードにも入る)。返信欄が空か前に入れた文のままなら入れ替え、利用者が書き足していれば前に入れた文の部分だけを入れ替える
- ページの中の `http` / `https` のリンクは既定のブラウザで開く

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
