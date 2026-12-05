import AppKit
import ImageIO
import UniformTypeIdentifiers

struct EncodedImageOutput {
    let data: Data
    let fileExtension: String
    let utType: UTType
    let pixelSize: NSSize

    var pasteboardType: NSPasteboard.PasteboardType {
        utType == .jpeg ? NSPasteboard.PasteboardType(UTType.jpeg.identifier) : .png
    }
}

struct EncodedClipboardImageOutput {
    let primary: EncodedImageOutput
    let tiffData: Data?
}

enum ImageOutputEncodingError: Error {
    case encodingFailed
}

enum ImageOutputEncoder {
    static func encodeAsync(
        image: NSImage,
        quality: ScreenshotImageQuality,
        completion: @escaping (Result<EncodedImageOutput, Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = encode(image: image, quality: quality)
            DispatchQueue.main.async { completion(result) }
        }
    }

    static func encodeClipboardAsync(
        image: NSImage,
        quality: ScreenshotImageQuality,
        completion: @escaping (Result<EncodedClipboardImageOutput, Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result: Result<EncodedClipboardImageOutput, Error> = encode(image: image, quality: quality).map { out in
                EncodedClipboardImageOutput(primary: out, tiffData: image.tiffDataPreservingBacking())
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    static func encode(image: NSImage, quality: ScreenshotImageQuality) -> Result<EncodedImageOutput, Error> {
        guard let cgImage = image.cgImagePreservingBacking() else {
            return .failure(ImageOutputEncodingError.encodingFailed)
        }
        let isJPEG = quality.fileExtension.lowercased() == "jpg" || quality.fileExtension.lowercased() == "jpeg"
        let utType: UTType = isJPEG ? .jpeg : .png
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, utType.identifier as CFString, 1, nil) else {
            return .failure(ImageOutputEncodingError.encodingFailed)
        }
        var props: [CFString: Any] = [:]
        if image.size.width > 0, image.size.height > 0 {
            props[kCGImagePropertyDPIWidth] = Double(cgImage.width) * 72.0 / Double(image.size.width)
            props[kCGImagePropertyDPIHeight] = Double(cgImage.height) * 72.0 / Double(image.size.height)
        }
        if isJPEG { props[kCGImageDestinationLossyCompressionQuality] = 0.92 }
        CGImageDestinationAddImage(dest, cgImage, props.isEmpty ? nil : (props as CFDictionary))
        guard CGImageDestinationFinalize(dest) else {
            return .failure(ImageOutputEncodingError.encodingFailed)
        }
        return .success(EncodedImageOutput(
            data: data as Data,
            fileExtension: quality.fileExtension,
            utType: utType,
            pixelSize: NSSize(width: cgImage.width, height: cgImage.height)
        ))
    }
}
