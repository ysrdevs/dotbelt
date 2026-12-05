import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What the tools on this shelf share: a picture opened along with the details stored in its file, a
/// blank canvas to draw it on again, and saving it with those details kept.
enum Rework {
    /// A picture file, opened.
    struct Opened {
        /// The picture, the right way up.
        let image: CGImage
        /// The kind of file it came from.
        let kind: UTType
        /// The details stored in the file (camera, place, date and so on), changed to say that the
        /// picture is the right way up as it stands.
        let details: CGImageMetadata?
        /// How many dots to the inch it prints at, when the file says.
        let density: [CFString: Any]

        /// The kind to save it as when the kind is meant to stay: its own, or when this Mac cannot
        /// write that kind, PNG if it can be seen through and JPEG if not.
        var kindToKeep: UTType {
            ImageKinds.writable.contains(kind) ? kind : Rework.hasAlpha(image) ? .png : .jpeg
        }
    }

    static func open(_ url: URL) throws -> Opened {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let kind = CGImageSourceGetType(source) as String?,
              CGImageSourceGetCount(source) > 0
        else { throw Problem("This is not a picture that can be opened.") }
        let image = try Picture.load(url)
        var density: [CFString: Any] = [:]
        if let stored = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            for key in [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] { density[key] = stored[key] }
        }
        return Opened(image: image, kind: UTType(kind) ?? .jpeg, details: details(of: source), density: density)
    }

    /// The details stored with the first picture in a file, changed to say that the picture is the
    /// right way up as it stands, which it is once it has been opened.
    static func details(of source: CGImageSource) -> CGImageMetadata? {
        var details: CGImageMetadata?
        if let stored = CGImageSourceCopyMetadataAtIndex(source, 0, nil), let copy = CGImageMetadataCreateMutableCopy(stored) {
            // The turn is in the pixels now, and the size written down may be about to go out of date.
            if CGImageMetadataCopyTagMatchingImageProperty(copy, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation) != nil {
                CGImageMetadataSetValueMatchingImageProperty(copy, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation, 1 as CFNumber)
            }
            for path in ["exif:PixelXDimension", "exif:PixelYDimension"] { CGImageMetadataRemoveTagWithPath(copy, nil, path as CFString) }
            details = copy
        }
        return details
    }

    /// Whether any of a picture can be seen through.
    static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: return true
        }
    }

    /// A blank canvas of the given size that holds colour the way `image` does, so that nothing is
    /// lost in drawing the picture onto it. `alpha` says whether it can be seen through.
    static func canvas(width: Int, height: Int, like image: CGImage, alpha: Bool) throws -> CGContext {
        if let space = image.colorSpace, space.model == .rgb || space.model == .monochrome {
            let deep = image.bitsPerComponent > 8
            var info = (alpha ? CGImageAlphaInfo.premultipliedLast : space.model == .rgb ? .noneSkipLast : .none).rawValue
            if deep { info |= CGBitmapInfo.byteOrder16Little.rawValue }
            if let made = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: deep ? 16 : 8, bytesPerRow: 0, space: space, bitmapInfo: info
            ) { return made }
        }
        // Anything out of the ordinary is drawn in everyday colour.
        guard width > 0, height > 0, let made = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue
        ) else { throw Problem("This picture is too large to work on.") }
        return made
    }

    /// Saves a reworked picture with the details of the file it came from. `quality` is from 0 to 1
    /// and only matters for kinds that lose detail. JPEG cannot be seen through, so a see-through
    /// picture saved as one is laid on white first.
    static func save(
        _ image: CGImage, from opened: Opened, to url: URL, as type: UTType, quality: Double = 0.9, lossless: Bool = false
    ) throws {
        var image = image
        if type == .jpeg, hasAlpha(image) {
            let flat = try canvas(width: image.width, height: image.height, like: image, alpha: false)
            let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            flat.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            flat.fill(whole)
            flat.draw(image, in: whole)
            guard let laid = flat.makeImage() else { throw Problem("The picture could not be saved.") }
            image = laid
        }
        // macOS does not write WebP; the library that comes with the app does.
        if type == .webP { return try WebP.save(image, to: url, quality: quality, lossless: lossless, details: opened.details) }
        guard let target = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw Problem("This Mac cannot save \(type.localizedDescription ?? "that kind of picture").")
        }
        var how = opened.density
        how[kCGImageDestinationLossyCompressionQuality] = quality
        CGImageDestinationAddImageAndMetadata(target, image, opened.details, how as CFDictionary)
        guard CGImageDestinationFinalize(target) else {
            try? FileManager.default.removeItem(at: url)
            throw Problem("The picture could not be saved.")
        }
    }
}
