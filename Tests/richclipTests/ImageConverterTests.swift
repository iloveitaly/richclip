import AppKit
import CoreGraphics
import ImageIO
@testable import richclip
import UniformTypeIdentifiers
import XCTest

private struct ImageInfo {
    let uti: String
    let width: Int
    let height: Int
}

final class ImageConverterTests: XCTestCase {
    override func setUp() {
        super.setUp()
        NSPasteboard.general.clearContents()
    }

    override func tearDown() {
        NSPasteboard.general.clearContents()
        super.tearDown()
    }

    func testDirectPNGPassthrough() throws {
        let pngData = try makeImageData(width: 24, height: 18, uti: UTType.png.identifier)
        let pasteboard = NSPasteboard.general
        pasteboard.declareTypes([.png], owner: nil)
        pasteboard.setData(pngData, forType: .png)

        let output = try ImageConverter.pasteImageData(from: pasteboard, targetUTI: UTType.png.identifier)
        XCTAssertEqual(output, pngData)
    }

    func testConvertTIFFToPNGViaCLI() throws {
        let tiffData = try makeImageData(width: 40, height: 30, uti: UTType.tiff.identifier)
        let pasteboard = NSPasteboard.general
        pasteboard.declareTypes([.tiff], owner: nil)
        pasteboard.setData(tiffData, forType: .tiff)

        let binaryPath = richClipBinaryPath()
        XCTAssertTrue(FileManager.default.fileExists(atPath: binaryPath))

        let defaultResult = try runRichClip(arguments: ["paste", "--convert"], binaryPath: binaryPath)
        XCTAssertEqual(defaultResult.status, 0)
        let defaultInfo = try inspectImage(defaultResult.stdout)
        XCTAssertEqual(defaultInfo.uti, UTType.png.identifier)
        XCTAssertEqual(defaultInfo.width, 40)
        XCTAssertEqual(defaultInfo.height, 30)

        let explicitResult = try runRichClip(arguments: ["paste", "--type", UTType.png.identifier, "--convert"], binaryPath: binaryPath)
        XCTAssertEqual(explicitResult.status, 0)
        let explicitInfo = try inspectImage(explicitResult.stdout)
        XCTAssertEqual(explicitInfo.uti, UTType.png.identifier)
        XCTAssertEqual(explicitInfo.width, 40)
        XCTAssertEqual(explicitInfo.height, 30)
    }

    func testConvertTIFFWithAlphaToJPEG() throws {
        let tiffData = try makeImageData(width: 32, height: 20, uti: UTType.tiff.identifier, alpha: 0.5)
        let pasteboard = NSPasteboard.general
        pasteboard.declareTypes([.tiff], owner: nil)
        pasteboard.setData(tiffData, forType: .tiff)

        let jpegData = try ImageConverter.pasteImageData(from: pasteboard, targetUTI: UTType.jpeg.identifier)
        let info = try inspectImage(jpegData)
        XCTAssertEqual(info.uti, UTType.jpeg.identifier)
        XCTAssertEqual(info.width, 32)
        XCTAssertEqual(info.height, 20)
    }

    func testConvertBMPAndHEICToPNG() throws {
        let bmpData = try makeImageData(width: 28, height: 14, uti: UTType.bmp.identifier)
        let bmpPNG = try ImageConverter.convertRasterData(bmpData, to: UTType.png.identifier)
        let bmpInfo = try inspectImage(bmpPNG)
        XCTAssertEqual(bmpInfo.uti, UTType.png.identifier)
        XCTAssertEqual(bmpInfo.width, 28)
        XCTAssertEqual(bmpInfo.height, 14)

        let heicData = try makeImageData(width: 36, height: 24, uti: UTType.heic.identifier)
        let heicPNG = try ImageConverter.convertRasterData(heicData, to: UTType.png.identifier)
        let heicInfo = try inspectImage(heicPNG)
        XCTAssertEqual(heicInfo.uti, UTType.png.identifier)
        XCTAssertEqual(heicInfo.width, 36)
        XCTAssertEqual(heicInfo.height, 24)
    }

    func testConvertPDFToPNGAtDoubleScale() throws {
        let pdfData = try makePDFData(width: 100, height: 50)
        let pasteboard = NSPasteboard.general
        pasteboard.declareTypes([.pdf], owner: nil)
        pasteboard.setData(pdfData, forType: .pdf)

        let pngData = try ImageConverter.pasteImageData(from: pasteboard, targetUTI: UTType.png.identifier)
        let info = try inspectImage(pngData)
        XCTAssertEqual(info.uti, UTType.png.identifier)
        XCTAssertEqual(info.width, 200)
        XCTAssertEqual(info.height, 100)
    }

    func testFinderFileURLImagePrefersActualFileOverIconTIFF() throws {
        let tempFile = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("finder_source.tiff")
        let fullSizeTIFF = try makeImageData(width: 120, height: 80, uti: UTType.tiff.identifier)
        try fullSizeTIFF.write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let iconTIFF = try makeImageData(width: 16, height: 16, uti: UTType.tiff.identifier)
        let pasteboard = NSPasteboard.general
        pasteboard.declareTypes([.fileURL, .tiff], owner: nil)
        pasteboard.setString(tempFile.absoluteString, forType: .fileURL)
        pasteboard.setData(iconTIFF, forType: .tiff)

        let output = try ImageConverter.pasteImageData(from: pasteboard, targetUTI: UTType.png.identifier)
        let info = try inspectImage(output)
        XCTAssertEqual(info.uti, UTType.png.identifier)
        XCTAssertEqual(info.width, 120)
        XCTAssertEqual(info.height, 80)
    }

    func testFinderFileURLNonImageRejectsIconTIFF() throws {
        let tempFile = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("notes.txt")
        try "not an image".write(to: tempFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let iconTIFF = try makeImageData(width: 16, height: 16, uti: UTType.tiff.identifier)
        let pasteboard = NSPasteboard.general
        pasteboard.declareTypes([.fileURL, .tiff], owner: nil)
        pasteboard.setString(tempFile.absoluteString, forType: .fileURL)
        pasteboard.setData(iconTIFF, forType: .tiff)

        XCTAssertThrowsError(try ImageConverter.pasteImageData(from: pasteboard, targetUTI: UTType.png.identifier)) { error in
            XCTAssertTrue(error.localizedDescription.contains("notes.txt"))
        }
    }

    func testConvertWithBase64ViaCLI() throws {
        let tiffData = try makeImageData(width: 22, height: 16, uti: UTType.tiff.identifier)
        let pasteboard = NSPasteboard.general
        pasteboard.declareTypes([.tiff], owner: nil)
        pasteboard.setData(tiffData, forType: .tiff)

        let binaryPath = richClipBinaryPath()
        XCTAssertTrue(FileManager.default.fileExists(atPath: binaryPath))

        let result = try runRichClip(arguments: ["paste", "--convert", "--base64"], binaryPath: binaryPath)
        XCTAssertEqual(result.status, 0)

        let base64String = try XCTUnwrap(String(data: result.stdout, encoding: .utf8))
        let decoded = try XCTUnwrap(Data(base64Encoded: base64String))
        let info = try inspectImage(decoded)
        XCTAssertEqual(info.uti, UTType.png.identifier)
        XCTAssertEqual(info.width, 22)
        XCTAssertEqual(info.height, 16)
    }

    func testPasteWithoutConvertDoesNotFallbackFromTIFFToPNG() throws {
        let tiffData = try makeImageData(width: 16, height: 16, uti: UTType.tiff.identifier)
        let pasteboard = NSPasteboard.general
        pasteboard.declareTypes([.tiff], owner: nil)
        pasteboard.setData(tiffData, forType: .tiff)

        let binaryPath = richClipBinaryPath()
        XCTAssertTrue(FileManager.default.fileExists(atPath: binaryPath))

        let result = try runRichClip(arguments: ["paste", "--type", UTType.png.identifier], binaryPath: binaryPath)
        XCTAssertEqual(result.status, 1)
    }

    func testConvertUnsupportedTargetExitsWithError() throws {
        let tiffData = try makeImageData(width: 16, height: 16, uti: UTType.tiff.identifier)
        let pasteboard = NSPasteboard.general
        pasteboard.declareTypes([.tiff], owner: nil)
        pasteboard.setData(tiffData, forType: .tiff)

        let binaryPath = richClipBinaryPath()
        XCTAssertTrue(FileManager.default.fileExists(atPath: binaryPath))

        let result = try runRichClip(arguments: ["paste", "--type", "public.plain-text", "--convert"], binaryPath: binaryPath)
        XCTAssertEqual(result.status, 1)
        let errorOutput = String(data: result.stderr, encoding: .utf8) ?? ""
        XCTAssertTrue(errorOutput.contains("Unsupported image conversion target"))
        XCTAssertTrue(errorOutput.contains("public.png, public.jpeg"))

        let tiffResult = try runRichClip(arguments: ["paste", "--type", UTType.tiff.identifier, "--convert"], binaryPath: binaryPath)
        XCTAssertEqual(tiffResult.status, 1)
        let tiffError = String(data: tiffResult.stderr, encoding: .utf8) ?? ""
        XCTAssertTrue(tiffError.contains("Unsupported image conversion target"))
        XCTAssertTrue(tiffError.contains("public.png, public.jpeg"))
    }

    func testConvertOnCopyExitsWithError() throws {
        let tempFile = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("convert_copy.txt")
        try "hello".write(to: tempFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let binaryPath = richClipBinaryPath()
        XCTAssertTrue(FileManager.default.fileExists(atPath: binaryPath))

        let result = try runRichClip(arguments: ["--convert", tempFile.path], binaryPath: binaryPath)
        XCTAssertEqual(result.status, 1)
        let errorOutput = String(data: result.stderr, encoding: .utf8) ?? ""
        XCTAssertTrue(errorOutput.contains("--convert is only supported when pasting"))
    }

    func testConvertCroppedPDFUsesCropBox() throws {
        let mediaBox = CGRect(x: 0, y: 0, width: 200, height: 100)
        let cropBox = CGRect(x: 20, y: 10, width: 60, height: 40)
        let pdfData = try makeCroppedPDFData(mediaBox: mediaBox, cropBox: cropBox)

        let pngData = try ImageConverter.convertPDFData(pdfData, to: UTType.png.identifier)
        let info = try inspectImage(pngData)
        XCTAssertEqual(info.uti, UTType.png.identifier)
        XCTAssertEqual(info.width, 120)
        XCTAssertEqual(info.height, 80)
    }

    func testDecodeRespectsEXIFOrientation() throws {
        let tiffData = try makeOrientedTIFFData(width: 40, height: 20, orientation: .right)
        let pngData = try ImageConverter.convertRasterData(tiffData, to: UTType.png.identifier)
        let info = try inspectImage(pngData)
        XCTAssertEqual(info.uti, UTType.png.identifier)
        XCTAssertEqual(info.width, 20)
        XCTAssertEqual(info.height, 40)
    }

    func testDecodeSelectsLargestMultiRepImage() throws {
        let tiffData = try makeMultiRepTIFFData(sizes: [(16, 16), (64, 48)])
        let pngData = try ImageConverter.convertRasterData(tiffData, to: UTType.png.identifier)
        let info = try inspectImage(pngData)
        XCTAssertEqual(info.uti, UTType.png.identifier)
        XCTAssertEqual(info.width, 64)
        XCTAssertEqual(info.height, 48)
    }
}

extension ImageConverterTests {
    private func makeCGImage(width: Int, height: Int, alpha: CGFloat = 1.0) throws -> CGImage {
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.9, alpha: alpha))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    private func makeImageData(width: Int, height: Int, uti: String, alpha: CGFloat = 1.0) throws -> Data {
        let cgImage = try makeCGImage(width: width, height: height, alpha: alpha)
        let mutableData = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(mutableData, uti as CFString, 1, nil))
        CGImageDestinationAddImage(destination, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return mutableData as Data
    }

    private func makeOrientedTIFFData(width: Int, height: Int, orientation: CGImagePropertyOrientation) throws -> Data {
        let cgImage = try makeCGImage(width: width, height: height)
        let mutableData = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(mutableData, UTType.tiff.identifier as CFString, 1, nil))
        let properties: CFDictionary = [kCGImagePropertyOrientation: orientation.rawValue] as CFDictionary
        CGImageDestinationAddImage(destination, cgImage, properties)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return mutableData as Data
    }

    private func makeMultiRepTIFFData(sizes: [(Int, Int)]) throws -> Data {
        let mutableData = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(mutableData, UTType.tiff.identifier as CFString, sizes.count, nil))
        for (width, height) in sizes {
            try CGImageDestinationAddImage(destination, makeCGImage(width: width, height: height), nil)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return mutableData as Data
    }

    private func makePDFData(width: CGFloat, height: CGFloat) throws -> Data {
        let mutableData = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: mutableData))
        var mediaBox = CGRect(x: 0, y: 0, width: width, height: height)
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))

        context.beginPDFPage(nil)
        context.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.2, alpha: 1.0))
        context.fill(mediaBox)
        context.endPDFPage()
        context.closePDF()

        return mutableData as Data
    }

    private func makeCroppedPDFData(mediaBox: CGRect, cropBox: CGRect) throws -> Data {
        let mutableData = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: mutableData))
        var mutableMediaBox = mediaBox
        var mutableCropBox = cropBox
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &mutableMediaBox, nil))

        let cropBoxData = Data(bytes: &mutableCropBox, count: MemoryLayout<CGRect>.size)
        let pageInfo = [kCGPDFContextCropBox as String: cropBoxData] as CFDictionary
        context.beginPDFPage(pageInfo)
        context.setFillColor(CGColor(red: 0.2, green: 0.7, blue: 0.3, alpha: 1.0))
        context.fill(mediaBox)
        context.endPDFPage()
        context.closePDF()

        return mutableData as Data
    }

    private func inspectImage(_ data: Data) throws -> ImageInfo {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let uti = try XCTUnwrap(CGImageSourceGetType(source) as String?)
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let width = try XCTUnwrap(properties[kCGImagePropertyPixelWidth] as? Int)
        let height = try XCTUnwrap(properties[kCGImagePropertyPixelHeight] as? Int)
        return ImageInfo(uti: uti, width: width, height: height)
    }
}
