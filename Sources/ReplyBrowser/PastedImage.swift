import AppKit

/// クリップボードにある画像 (スクリーンショット等) の取り出し。
enum PastedImage {
    /// `pasteboard` に画像だけがある時に、その画像を PNG のデータで返す。画像が無い時と、文もある時は nil を返す
    /// (文と画像の両方を置くコピー (表計算のセル等) は、今までどおり文として貼るため)。
    static func pngData(from pasteboard: NSPasteboard) -> Data? {
        guard pasteboard.string(forType: .string) == nil else { return nil }
        if let png = pasteboard.data(forType: .png) {
            return png
        }
        guard let tiff = pasteboard.data(forType: .tiff), let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }
}
