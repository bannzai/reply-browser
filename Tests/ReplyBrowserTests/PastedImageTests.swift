import AppKit
import XCTest
@testable import ReplyBrowser

final class PastedImageTests: XCTestCase {
    /// テストごとに作る、利用者のクリップボード (general) とは別のクリップボード。
    private var pasteboard: NSPasteboard!

    override func setUp() {
        pasteboard = NSPasteboard.withUniqueName()
        pasteboard.clearContents()
    }

    override func tearDown() {
        pasteboard.releaseGlobally()
    }

    /// 2 × 2 の画像を、種類 type のデータにして返す。
    private func imageData(_ type: NSBitmapImageRep.FileType) throws -> Data {
        try XCTUnwrap(try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )).representation(using: type, properties: [:]))
    }

    /// PNG のファイルの先頭の 8 バイト。
    private let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    func testPNGOnThePasteboardIsReturnedAsItIs() throws {
        let png = try imageData(.png)
        pasteboard.setData(png, forType: .png)

        XCTAssertEqual(PastedImage.pngData(from: pasteboard), png)
    }

    func testTIFFOnThePasteboardIsConvertedToPNG() throws {
        pasteboard.setData(try imageData(.tiff), forType: .tiff)

        let png = try XCTUnwrap(PastedImage.pngData(from: pasteboard))
        XCTAssertEqual(png.prefix(8), pngSignature)
        XCTAssertEqual(NSBitmapImageRep(data: png)?.pixelsWide, 2)
    }

    func testAPasteboardWithTextIsNotTreatedAsAnImageEvenWhenItAlsoHasAnImage() throws {
        pasteboard.declareTypes([.string, .png], owner: nil)
        pasteboard.setString("セルの文", forType: .string)
        pasteboard.setData(try imageData(.png), forType: .png)

        XCTAssertNil(PastedImage.pngData(from: pasteboard))
    }

    func testOnlyCommandVIsThePasteShortcut() {
        XCTAssertTrue(PastedImage.isPasteShortcut(modifiers: .command, key: "v"))
        XCTAssertTrue(PastedImage.isPasteShortcut(modifiers: [.command, .numericPad], key: "v"), "判定に使わない修飾キーは無視する")
        XCTAssertFalse(PastedImage.isPasteShortcut(modifiers: [.command, .shift], key: "v"), "⇧⌘V")
        XCTAssertFalse(PastedImage.isPasteShortcut(modifiers: [.command, .option], key: "v"), "⌥⌘V")
        XCTAssertFalse(PastedImage.isPasteShortcut(modifiers: [.command, .control], key: "v"), "⌃⌘V")
        XCTAssertFalse(PastedImage.isPasteShortcut(modifiers: [], key: "v"), "修飾キーなしの v")
        XCTAssertFalse(PastedImage.isPasteShortcut(modifiers: .command, key: "c"), "⌘C")
        XCTAssertFalse(PastedImage.isPasteShortcut(modifiers: .command, key: nil))
    }

    func testAPasteboardWithoutAnImageReturnsNil() {
        XCTAssertNil(PastedImage.pngData(from: pasteboard), "空のクリップボード")
        pasteboard.setString("文だけ", forType: .string)
        XCTAssertNil(PastedImage.pngData(from: pasteboard), "文だけのクリップボード")
        pasteboard.clearContents()
        pasteboard.setData(Data("画像でない".utf8), forType: .tiff)
        XCTAssertNil(PastedImage.pngData(from: pasteboard), "TIFF として読めないデータ")
    }
}
