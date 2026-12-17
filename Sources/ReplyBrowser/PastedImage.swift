import AppKit

/// 返信欄への画像の貼り付けの判定と、クリップボードにある画像の取り出し。
enum PastedImage {
    /// キーの入力 (押されている修飾キー `modifiers` と、修飾キーを除いた文字 `key`) が、貼り付けのショートカット (⌘V) かを返す。
    /// ⇧⌘V・⌥⌘V のように ⌘ 以外の修飾キーも押している入力は、別の操作なので含めない。
    static func isPasteShortcut(modifiers: NSEvent.ModifierFlags, key: String?) -> Bool {
        modifiers.intersection([.command, .shift, .option, .control]) == .command && key == "v"
    }

    /// `pasteboard` に画像だけがある時に、その画像を PNG のデータで返す。画像が無い時と、文もある時は nil を返す
    /// (文があるクリップボードは、今までどおり文として貼るため)。
    static func pngData(from pasteboard: NSPasteboard) -> Data? {
        guard pasteboard.string(forType: .string) == nil else { return nil }
        if let png = pasteboard.data(forType: .png) {
            return png
        }
        guard let tiff = pasteboard.data(forType: .tiff), let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }
}
