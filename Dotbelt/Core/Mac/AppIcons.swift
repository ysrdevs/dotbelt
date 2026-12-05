import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Saves an app's icon as a picture, or as an icon file with every size in it.
///
/// The icon is read from the icon file the app names in its Info.plist. Many apps now keep only a
/// small one there and the real thing elsewhere, so when that file is missing or too small for the
/// size asked for, the icon is the one the Finder shows.
struct AppIcons: EachFileTool {
    let info = ToolInfo(
        id: "app-icons", name: "App Icons", summary: "Save any app's icon as a picture.",
        group: .mac, symbol: "arrow.down.app.fill",
        words: ["icon", "icns", "png", "logo", "extract", "export", "application", "artwork"]
    )
    let accepts: [UTType] = [.applicationBundle]
    // An app is a folder. Taken as it is, it stays one thing; the file list, which goes by the
    // ending of a name, does not know an app from a plain folder and would open it up.
    let takesFolders = true
    let verb = "Save"
    let doing = "Saving"
    let options = [
        Option(
            key: "format", label: "Save as", kind: .pick([("png", "PNG"), ("icns", "ICNS")]), start: "png",
            hint: "ICNS is the Mac's own kind of icon file, with every size in it."
        ),
        Option(
            key: "size", label: "Size", kind: .pick(AppIcons.sides.map { (String($0), "\($0) × \($0)") }), start: "1024",
            when: { $0["format"] != "icns" }
        ),
    ]

    /// The sizes offered, in pixels along each side.
    static let sides = [1024, 512, 256, 128]

    func make(_ input: URL, _ job: Job) throws -> Output {
        guard (try? FileManager.default.attributesOfItem(atPath: input.path)) != nil else {
            throw Problem("\(input.lastPathComponent) is no longer there.")
        }
        guard AppIcons.isApp(input) else { throw Problem("\(input.lastPathComponent) is not an app.") }
        let name = input.deletingPathExtension().lastPathComponent
        let own = AppIcons.iconFile(of: input)

        if job.settings["format"] == "icns" {
            let place = job.place(name, "icns")
            do {
                // An icon file that goes up to full size is the app's own work: it is copied as it is.
                if let own, (AppIcons.sizes(in: own).max() ?? 0) >= 512 {
                    try FileManager.default.copyItem(at: own, to: place)
                } else {
                    try AppIcons.write(AppIcons.shown(for: input), to: place)
                }
            } catch {
                try? FileManager.default.removeItem(at: place)
                throw error as? Problem ?? Problem("The icon of \(name) could not be saved.")
            }
            let sizes = AppIcons.sizes(in: place)
            guard let largest = sizes.max() else {
                try? FileManager.default.removeItem(at: place)
                throw Problem("The icon of \(name) could not be saved.")
            }
            return Output(source: input, file: place, note: "\(sizes.count) sizes, up to \(largest) × \(largest)")
        }

        let asked = job.settings.whole("size")
        let side = AppIcons.sides.contains(asked) ? asked : 1024
        guard let picture = own.flatMap({ AppIcons.picture(in: $0, side: side) }) ?? AppIcons.picture(of: AppIcons.shown(for: input), side: side) else {
            throw Problem("The icon of \(name) could not be read.")
        }
        let place = job.place(name, "png")
        try Picture.save(picture, to: place, as: .png)
        return Output(source: input, file: place, note: "\(picture.width) × \(picture.height)")
    }

    /// Whether this is an app: a folder that macOS itself takes for one.
    static func isApp(_ url: URL) -> Bool {
        guard url.isFolder else { return false }
        return (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)?.conforms(to: .applicationBundle) == true
    }

    /// The icon file an app names in its Info.plist, if it is really there. The name may be given
    /// with or without its ending.
    static func iconFile(of app: URL) -> URL? {
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        guard let about = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")),
              let name = about["CFBundleIconFile"] as? String, !name.isEmpty, !name.contains("/")
        else { return nil }
        let file = contents.appendingPathComponent("Resources/" + (name.lowercased().hasSuffix(".icns") ? name : name + ".icns"))
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// The widths in pixels of the pictures in an icon file.
    static func sizes(in file: URL) -> [Int] {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return [] }
        return (0..<CGImageSourceGetCount(source)).compactMap { index in
            (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])?[kCGImagePropertyPixelWidth] as? Int
        }
    }

    /// The picture in an icon file that is `side` pixels wide, or the next larger one made smaller.
    /// Nil when every picture in it is smaller than that: a small one is never blown up.
    static func picture(in file: URL, side: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        let widths = (0..<CGImageSourceGetCount(source)).map { index in
            ((CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])?[kCGImagePropertyPixelWidth] as? Int) ?? 0
        }
        guard let best = widths.indices.filter({ widths[$0] >= side }).min(by: { widths[$0] < widths[$1] }),
              let image = CGImageSourceCreateImageAtIndex(source, best, nil)
        else { return nil }
        return fit(image, side: side)
    }

    /// The icon the Finder shows for an app, which macOS keeps in every size.
    static func shown(for app: URL) -> NSImage {
        NSWorkspace.shared.icon(forFile: app.path)
    }

    /// One size of an icon the Finder shows. `points` chooses between two pictures of the same
    /// number of pixels: the one drawn to be seen at that many points across is preferred.
    static func picture(of icon: NSImage, side: Int, points: Int? = nil) -> CGImage? {
        let large = icon.representations.filter { $0.pixelsWide >= side }
        let best = large.filter { $0.pixelsWide == side && Int($0.size.width) == points }.first
            ?? large.min { $0.pixelsWide < $1.pixelsWide }
        guard let image = best?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return fit(image, side: side)
    }

    /// A picture `side` pixels square, in plain colour with eight bits to each part. One that is
    /// already so is handed back untouched.
    private static func fit(_ image: CGImage, side: Int) -> CGImage? {
        if image.width == side, image.height == side, image.bitsPerComponent == 8, image.colorSpace?.model == .rgb { return image }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        return context.makeImage()
    }

    /// Writes an icon file holding the ten pictures a Mac icon is made of: five sizes, each also at
    /// twice the detail for sharp screens.
    static func write(_ icon: NSImage, to file: URL) throws {
        let wanted: [(points: Int, detail: Int)] = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]
        guard let target = CGImageDestinationCreateWithURL(file as CFURL, UTType.icns.identifier as CFString, wanted.count, nil) else {
            throw Problem("This Mac cannot write icon files.")
        }
        for (points, detail) in wanted {
            guard let picture = picture(of: icon, side: points * detail, points: points) else { throw Problem("The icon could not be read.") }
            // The dots to an inch are what mark a picture as the sharp one of its pair.
            CGImageDestinationAddImage(target, picture, [kCGImagePropertyDPIWidth: 72 * detail, kCGImagePropertyDPIHeight: 72 * detail] as CFDictionary)
        }
        guard CGImageDestinationFinalize(target) else { throw Problem("The icon file could not be saved.") }
    }
}
