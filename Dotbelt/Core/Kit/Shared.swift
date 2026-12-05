import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Helpers more than one shelf of tools needs.

enum PDFFile {
    /// Opens a PDF, saying plainly why not when it cannot.
    static func open(_ url: URL, password: String = "") throws -> PDFDocument {
        guard let document = PDFDocument(url: url) else {
            throw Problem("\(url.lastPathComponent) is not a PDF that can be opened.")
        }
        if document.isLocked, password.isEmpty || !document.unlock(withPassword: password) {
            throw Problem(password.isEmpty
                ? "\(url.lastPathComponent) needs a password. Unlock it first."
                : "That is not the password for \(url.lastPathComponent).")
        }
        return document
    }
}

enum ImageKinds {
    /// The kinds of picture that can be written: those macOS writes, and WebP when the library that
    /// writes it is in this copy of the app.
    static let writable: Set<UTType> = Set(
        (CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []).compactMap { UTType($0) }
    ).union(WebP.available ? [.webP] : [])

    /// How many pictures to work on at once when these kinds may be written. HEIC and AVIF are made
    /// by the video chip, which takes a lot of memory for each picture it has in hand and is no
    /// quicker with more, so they get a few lanes. 0 leaves it to the job.
    static func lanes(writing kinds: [UTType?]) -> Int {
        kinds.contains { $0 == .heic || $0?.identifier == "public.avif" || $0?.identifier == "public.heics" } ? 6 : 0
    }

    /// The ending a picture file of this kind should have: the original's own when the kind has not
    /// changed, and "jpg" rather than "jpeg".
    static func ending(_ type: UTType, like input: URL? = nil) -> String {
        if let input, input.kind == type, !input.pathExtension.isEmpty { return input.pathExtension }
        if type == .jpeg { return "jpg" }
        return type.preferredFilenameExtension ?? "img"
    }
}

enum Picture {
    /// The width and height of a picture as it is shown, with any turn stored in the file applied.
    static func size(_ url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        let turn = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return turn >= 5 ? (height, width) : (width, height)
    }

    /// Opens a picture the right way up. `longest` makes it no larger than that many pixels on its
    /// longest side.
    static func load(_ url: URL, longest: Int? = nil) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let size = size(url) else {
            throw Problem("\(url.lastPathComponent) is not a picture that can be opened.")
        }
        let side = min(longest ?? Int.max, max(size.width, size.height))
        let how: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, how as CFDictionary) else {
            throw Problem("\(url.lastPathComponent) could not be read.")
        }
        return image
    }

    /// Saves a picture. `quality` is from 0 to 1 and only matters for kinds that lose detail.
    static func save(
        _ image: CGImage, to url: URL, as type: UTType, quality: Double = 0.9, properties: [CFString: Any] = [:]
    ) throws {
        // macOS does not write WebP; the library that comes with the app does.
        if type == .webP { return try WebP.save(image, to: url, quality: quality) }
        guard let target = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw Problem("This Mac cannot save \(type.localizedDescription ?? "that kind of picture").")
        }
        var how = properties
        how[kCGImageDestinationLossyCompressionQuality] = quality
        CGImageDestinationAddImage(target, image, how as CFDictionary)
        guard CGImageDestinationFinalize(target) else {
            try? FileManager.default.removeItem(at: url)
            throw Problem("The picture could not be saved.")
        }
    }
}

enum Wait {
    private final class Box<T>: @unchecked Sendable {
        var result: Result<T, Error>?
    }

    /// Runs work that is written with async and waits for it to end. Tools run on a background thread,
    /// where waiting is fine; never call this on the main thread.
    static func on<T>(_ work: @escaping () async throws -> T) throws -> T {
        let box = Box<T>(), done = DispatchSemaphore(value: 0)
        Task.detached {
            do { box.result = .success(try await work()) } catch { box.result = .failure(error) }
            done.signal()
        }
        done.wait()
        return try box.result!.get()
    }
}
