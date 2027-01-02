/// UI テストが要素を探すための識別子。
enum AccessibilityID {
    /// サイドバーの下の、質問が届いた時にアプリを前面に出すかの切り替え。
    static let comesToFrontToggle = "comesToFrontToggle"
    static let tabList = "tabList"
    static let replyEditor = "replyEditor"
    static let sendButton = "sendButton"
    static let sendAndCloseButton = "sendAndCloseButton"
    static let closeTabButton = "closeTabButton"
    static let replyCount = "replyCount"
    /// 返信を受け取らないページで、返信欄の代わりに出す文。
    static let replyNotAccepted = "replyNotAccepted"
}
