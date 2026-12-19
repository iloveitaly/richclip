import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ImageConversionError: LocalizedError {
    case clipboardEmpty
    case unsupportedTarget(String)
    case fileURLNotAnImage(String)
    case noConvertibleImage([String])
    case conversionFailed(String)

    var errorDescription: String? {
        switch self {
        case .clipboardEmpty:
            "Clipboard is empty"
        case let .unsupportedTarget(uti):
            "Unsupported image conversion target '\(uti)'. Supported targets: \(ImageConverter.supportedTargetUTIs.joined(separator: ", "))"
        case let .fileURLNotAnImage(name):
            "Clipboard contains file '\(name)' which is not a convertible image"
        case let .noConvertibleImage(types):
            "No convertible image found on clipboard. Available types: \(types.joined(separator: ", "))"
        case let .conversionFailed(uti):
            "Failed to convert clipboard image to '\(uti)'"
        }
    }
}

enum ImageConverter {
    static let supportedTargetUTIs: [String] = [
        UTType.png.identifier,
        UTType.jpeg.identifier,
    ]

    /// Ordered to prefer lossless/common clipboard formats before lossy or niche ones.
    private static let preferredRasterUTIs: [String] = [
        "public.png",
        "public.tiff",
        "public.heic",
        "public.heif",
        "public.jpeg",
        "org.webmproject.webp",
        "com.compuserve.gif",
        "public.jpeg-2000",
        "public.jp2",
        "com.microsoft.bmp",
        "com.apple.icns",
    ]

    private static let jpegQuality: Double = 0.9
    private static let defaultPDFScale: CGFloat = 2.0

    static func pasteImageData(from pasteboard: NSPasteboard, targetUTI: String) throws -> Data {
        guard supportedTargetUTIs.contains(targetUTI) else {
            throw ImageConversionError.unsupportedTarget(targetUTI)
        }

        guard let types = pasteboard.types, !types.isEmpty else {
            throw ImageConversionError.clipboardEmpty
        }

        // Finder places both public.file-url and a low-res icon public.tiff on the clipboard.
        // Always resolve the actual file URL first so we never return the Finder icon.
        if types.contains(.fileURL) {
            return try pasteImageFromFileURL(on: pasteboard, targetUTI: targetUTI)
        }

        let targetType = NSPasteboard.PasteboardType(targetUTI)
        if let exactData = pasteboard.data(forType: targetType) {
            return exactData
        }

        if let rasterData = findBestRasterData(on: pasteboard, types: types) {
            return try convertRasterData(rasterData, to: targetUTI)
        }

        if let pdfData = pasteboard.data(forType: NSPasteboard.PasteboardType(UTType.pdf.identifier)) {
            return try convertPDFData(pdfData, to: targetUTI)
        }

        throw ImageConversionError.noConvertibleImage(types.map(\.rawValue))
    }

    static func convertRasterData(_ data: Data, to targetUTI: String) throws -> Data {
        guard supportedTargetUTIs.contains(targetUTI) else {
            throw ImageConversionError.unsupportedTarget(targetUTI)
        }

        guard let image = decodeBestCGImage(from: data),
              let encoded = encode(image, to: targetUTI)
        else {
            throw ImageConversionError.conversionFailed(targetUTI)
        }

        return encoded
    }

    static func convertPDFData(_ data: Data, to targetUTI: String, scale: CGFloat = defaultPDFScale) throws -> Data {
        guard supportedTargetUTIs.contains(targetUTI) else {
            throw ImageConversionError.unsupportedTarget(targetUTI)
        }

        guard let image = rasterizePDF(data, scale: scale),
              let encoded = encode(image, to: targetUTI)
        else {
            throw ImageConversionError.conversionFailed(targetUTI)
        }

        return encoded
    }

    static func resolveFileURL(from pasteboard: NSPasteboard) -> URL? {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let url = urls.first
        {
            return (url as NSURL).filePathURL ?? url.standardizedFileURL
        }

        guard let urlString = pasteboard.string(forType: .fileURL),
              let url = URL(string: urlString)
        else {
            return nil
        }

        return (url as NSURL).filePathURL ?? url.standardizedFileURL
    }

    static func decodeBestCGImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }

        let count = CGImageSourceGetCount(source)
        guard count > 0 else {
            return nil
        }

        // Select the largest representation so multi-size ICNS/TIFF payloads do not yield a thumbnail.
        var bestIndex = 0
        var bestArea = 0

        for index in 0 ..< count {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int
            else {
                continue
            }

            let area = width * height
            if area > bestArea {
                bestArea = area
                bestIndex = index
            }
        }

        guard let cgImage = CGImageSourceCreateImageAtIndex(source, bestIndex, nil) else {
            return nil
        }

        let properties = CGImageSourceCopyPropertiesAtIndex(source, bestIndex, nil) as? [CFString: Any]
        guard let rawOrientation = properties?[kCGImagePropertyOrientation] as? UInt32,
              let orientation = CGImagePropertyOrientation(rawValue: rawOrientation),
              orientation != .up
        else {
            return cgImage
        }

        return orientImage(cgImage, orientation: orientation) ?? cgImage
    }

    static func orientImage(_ image: CGImage, orientation: CGImagePropertyOrientation) -> CGImage? {
        if orientation == .up {
            return image
        }

        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let layout = orientationLayout(for: orientation, width: width, height: height)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: layout.width,
                  height: layout.height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
              )
        else {
            return nil
        }

        context.concatenate(layout.transform)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    static func rasterizePDF(_ data: Data, scale: CGFloat = defaultPDFScale) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider),
              let page = document.page(at: 1)
        else {
            return nil
        }

        // Use cropBox so Preview/Keynote crops are respected; falls back to mediaBox when unset.
        let cropBox = page.getBoxRect(.cropBox)
        guard cropBox.width > 0, cropBox.height > 0 else {
            return nil
        }

        let pixelWidth = max(1, Int((cropBox.width * scale).rounded()))
        let pixelHeight = max(1, Int((cropBox.height * scale).rounded()))
        let targetRect = CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight)

        // Render with CoreGraphics directly so PDF rasterization works in headless CI without WindowServer.
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: pixelWidth,
                  height: pixelHeight,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
              )
        else {
            return nil
        }

        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(targetRect)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: targetRect, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        return context.makeImage()
    }

    static func encode(_ image: CGImage, to targetUTI: String) -> Data? {
        let imageToEncode: CGImage = if targetUTI == UTType.jpeg.identifier, hasAlphaChannel(image) {
            flattenAlphaOntoWhite(image) ?? image
        } else {
            image
        }

        let mutableData = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(mutableData, targetUTI as CFString, 1, nil) else {
            return nil
        }

        let properties: CFDictionary? = if targetUTI == UTType.jpeg.identifier {
            [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary
        } else {
            nil
        }

        CGImageDestinationAddImage(destination, imageToEncode, properties)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }

        return mutableData as Data
    }
}

private struct OrientationLayout {
    let width: Int
    let height: Int
    let transform: CGAffineTransform
}

extension ImageConverter {
    private static func orientationLayout(
        for orientation: CGImagePropertyOrientation,
        width: CGFloat,
        height: CGFloat,
    ) -> OrientationLayout {
        let w = Int(width)
        let h = Int(height)
        // Maps image corners into a bottom-left-origin CoreGraphics canvas for each EXIF orientation.
        return switch orientation {
        case .up: OrientationLayout(width: w, height: h, transform: .identity)
        case .upMirrored: OrientationLayout(width: w, height: h, transform: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: width, ty: 0))
        case .down: OrientationLayout(width: w, height: h, transform: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: width, ty: height))
        case .downMirrored: OrientationLayout(width: w, height: h, transform: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: height))
        case .leftMirrored: OrientationLayout(width: h, height: w, transform: CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: height, ty: width))
        case .right: OrientationLayout(width: h, height: w, transform: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: width))
        case .rightMirrored: OrientationLayout(width: h, height: w, transform: CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0))
        case .left: OrientationLayout(width: h, height: w, transform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: height, ty: 0))
        }
    }

    private static func pasteImageFromFileURL(on pasteboard: NSPasteboard, targetUTI: String) throws -> Data {
        guard let url = resolveFileURL(from: pasteboard) else {
            let availableTypes = pasteboard.types?.map(\.rawValue) ?? []
            throw ImageConversionError.noConvertibleImage(availableTypes)
        }

        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        guard exists, !isDirectory.boolValue else {
            throw ImageConversionError.fileURLNotAnImage(url.lastPathComponent)
        }

        let utType = UTType(filenameExtension: url.pathExtension)
        let isPDF = utType?.conforms(to: .pdf) == true
        let isImage = utType?.conforms(to: .image) == true

        guard isImage || isPDF else {
            throw ImageConversionError.fileURLNotAnImage(url.lastPathComponent)
        }

        let fileData = try Data(contentsOf: url)
        if utType?.identifier == targetUTI {
            return fileData
        }

        return if isPDF {
            try convertPDFData(fileData, to: targetUTI)
        } else {
            try convertRasterData(fileData, to: targetUTI)
        }
    }

    private static func findBestRasterData(on pasteboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Data? {
        let available = Set(types.map(\.rawValue))

        for uti in preferredRasterUTIs where available.contains(uti) {
            if let data = pasteboard.data(forType: NSPasteboard.PasteboardType(uti)) {
                return data
            }
        }

        for type in types where UTType(type.rawValue)?.conforms(to: .image) == true {
            if let data = pasteboard.data(forType: type) {
                return data
            }
        }

        return nil
    }

    private static func hasAlphaChannel(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast:
            true
        default:
            false
        }
    }

    private static func flattenAlphaOntoWhite(_ image: CGImage) -> CGImage? {
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: image.width,
                  height: image.height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue,
              )
        else {
            return nil
        }

        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage()
    }
}
