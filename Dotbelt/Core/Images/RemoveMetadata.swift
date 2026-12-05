import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Takes out the details stored inside pictures: where and when they were taken, the camera, and the
/// rest. The picture looks as it did. A JPEG's pixels are copied across as they are; other kinds are
/// saved again, which loses nothing for PNG and TIFF and very little for HEIC.
struct RemoveMetadata: EachFileTool {
    let info = ToolInfo(
        id: "remove-metadata", name: "Remove Metadata", summary: "Strip location, camera and date from pictures.",
        group: .images, symbol: "tag.slash", words: ["exif", "gps", "privacy", "strip", "clean", "details", "place"]
    )
    let accepts: [UTType] = [.image]
    let verb = "Clean"
    let doing = "Cleaning"
    let options = [
        Option(
            key: "what", label: "Remove", kind: .pick([("all", "Everything"), ("place", "Location")]), start: "all",
            hint: "Location takes out only where the picture was taken, and keeps the camera and date."
        ),
    ]

    func lanes(for job: Job) -> Int {
        ImageKinds.lanes(writing: job.inputs.map(\.kind))
    }

    func make(_ input: URL, _ job: Job) throws -> Output {
        guard let source = CGImageSourceCreateWithURL(input as CFURL, nil), let from = CGImageSourceGetType(source) as String?,
              CGImageSourceGetCount(source) > 0
        else { throw Problem("This is not a picture that can be opened.") }
        let all = job.settings["what"] != "place"
        let stored = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]

        // With no location inside there is nothing to take out, and the file goes through untouched.
        if !all, !RemoveMetadata.hasPlace(source) {
            let place = job.place(like: input)
            try FileManager.default.copyItem(at: input, to: place)
            return Output(source: input, file: place, note: "Had no location in it")
        }

        // The kind of file stays, unless this Mac cannot write that kind.
        let kind = UTType(from) ?? .jpeg
        let seeThrough = stored[kCGImagePropertyHasAlpha] as? Bool ?? false
        let type = ImageKinds.writable.contains(kind) ? kind : seeThrough ? .png : .jpeg
        let place = job.place(like: input, ImageKinds.ending(type, like: input))
        // Only where there was a location to take out is it said to have gone.
        let done = all ? "" : "Location removed"

        if kind == .jpeg, CGImageSourceGetCount(source) == 1, RemoveMetadata.copy(source, to: place, all: all),
           RemoveMetadata.isClean(place, all: all) {
            return Output(source: input, file: place, note: done)
        }
        try? FileManager.default.removeItem(at: place)
        if type == .webP {
            // Saved again with nothing but the picture, or with everything but where it was taken.
            var kept: CGImageMetadata?
            if !all, let details = Rework.details(of: source).flatMap({ CGImageMetadataCreateMutableCopy($0) }) {
                for tag in RemoveMetadata.tags(details) where RemoveMetadata.isPlace(tag) {
                    CGImageMetadataRemoveTagWithPath(details, nil, tag as CFString)
                }
                kept = details
            }
            do {
                try WebP.save(try Picture.load(input), to: place, quality: 0.92, details: kept)
                guard RemoveMetadata.isClean(place, all: all) else { throw Problem("The details could not be taken out of this picture.") }
            } catch {
                try? FileManager.default.removeItem(at: place)
                throw error
            }
            return Output(source: input, file: place, note: done)
        }
        do {
            try RemoveMetadata.saveAgain(source, to: place, as: type, all: all, job)
            guard RemoveMetadata.isClean(place, all: all) else { throw Problem("The details could not be taken out of this picture.") }
        } catch {
            try? FileManager.default.removeItem(at: place)
            throw error
        }
        return Output(source: input, file: place, note: type == kind ? done : "Saved as \(type == .png ? "PNG" : "JPEG")")
    }

    // MARK: What counts as a place

    /// Details that say where a picture was taken, besides everything that starts "exif:GPS".
    private static let placeTags: Set<String> = [
        "photoshop:City", "photoshop:State", "photoshop:Country", "Iptc4xmpCore:Location", "Iptc4xmpCore:CountryCode",
        "Iptc4xmpExt:LocationShown", "Iptc4xmpExt:LocationCreated",
    ]
    private static let placeKeys: [CFString] = [
        kCGImagePropertyIPTCCity, kCGImagePropertyIPTCSubLocation, kCGImagePropertyIPTCProvinceState,
        kCGImagePropertyIPTCCountryPrimaryLocationCode, kCGImagePropertyIPTCCountryPrimaryLocationName,
        kCGImagePropertyIPTCContentLocationCode, kCGImagePropertyIPTCContentLocationName,
    ]

    private static func isPlace(_ tag: String) -> Bool {
        tag.hasPrefix("exif:GPS") || placeTags.contains(tag)
    }

    /// The names of the details in a picture, such as "tiff:Make".
    private static func tags(_ details: CGImageMetadata) -> [String] {
        var names: [String] = []
        CGImageMetadataEnumerateTagsUsingBlock(details, nil, nil) { name, _ in
            names.append(name as String)
            return true
        }
        return names
    }

    /// Whether any picture in a file says where it was taken.
    private static func hasPlace(_ source: CGImageSource) -> Bool {
        (0..<CGImageSourceGetCount(source)).contains { index in
            let stored = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
            let press = stored[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]
            if stored[kCGImagePropertyGPSDictionary] != nil || placeKeys.contains(where: { press[$0] != nil }) { return true }
            return CGImageSourceCopyMetadataAtIndex(source, index, nil).map { tags($0).contains(where: isPlace) } ?? false
        }
    }

    // MARK: Checking the result

    /// What may be left in the two groups of details every picture file has, when everything is to
    /// go: which way up it is, how it is packed and how large it prints.
    private static let plain: [CFString: Set<String>] = [
        kCGImagePropertyTIFFDictionary: [
            "Orientation", "XResolution", "YResolution", "ResolutionUnit", "Compression", "PhotometricInterpretation", "TileWidth",
            "TileLength", "BitsPerSample", "SamplesPerPixel", "PlanarConfiguration",
        ],
        kCGImagePropertyExifDictionary: [
            "PixelXDimension", "PixelYDimension", "ColorSpace", "ComponentsConfiguration", "ExifVersion", "FlashPixVersion",
        ],
    ]

    /// Whether a saved file is free of what was to be removed. Every result is checked before it is
    /// handed over, so that a file which still says where it was taken is never passed off as clean.
    static func isClean(_ url: URL, all: Bool) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else { return false }
        if hasPlace(source) { return false }
        guard all else { return true }
        for index in 0..<CGImageSourceGetCount(source) {
            let stored = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
            for (group, allowed) in plain {
                guard let inside = stored[group] as? [String: Any] else { continue }
                if !Set(inside.keys).isSubset(of: allowed) { return false }
            }
            // Press details, lens details and the notes camera makers add.
            let names = stored.keys.map { $0 as String }
            if names.contains(where: { $0 == kCGImagePropertyIPTCDictionary as String || $0 == kCGImagePropertyExifAuxDictionary as String || $0.hasPrefix("{Maker") }) {
                return false
            }
        }
        return true
    }

    // MARK: Two ways of removing

    /// Copies a JPEG with its details changed and its pixels untouched. False if ImageIO cannot.
    private static func copy(_ source: CGImageSource, to place: URL, all: Bool) -> Bool {
        guard let type = CGImageSourceGetType(source), let target = CGImageDestinationCreateWithURL(place as CFURL, type, 1, nil) else {
            return false
        }
        let details = CGImageMetadataCreateMutable()
        if all {
            // Everything is replaced by the one detail a photo cannot do without: which way up it
            // goes. Without it, one taken with the camera on its side would come out lying on its side.
            let stored = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
            if let turn = stored[kCGImagePropertyOrientation] as? Int, turn != 1 {
                CGImageMetadataSetValueMatchingImageProperty(details, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation, turn as CFNumber)
            }
        } else if let stored = CGImageSourceCopyMetadataAtIndex(source, 0, nil) {
            // When details are merged into those already there, one given as null is one to take out.
            for tag in tags(stored) where isPlace(tag) { CGImageMetadataSetValueWithPath(details, nil, tag as CFString, kCFNull) }
        }
        let how: [CFString: Any] = [kCGImageDestinationMetadata: details, kCGImageDestinationMergeMetadata: !all]
        return CGImageDestinationCopyImageSource(target, source, how as CFDictionary, nil)
    }

    /// Saves every picture in the file again with only the details that are to stay.
    private static func saveAgain(_ source: CGImageSource, to place: URL, as type: UTType, all: Bool, _ job: Job) throws {
        // A moving picture keeps all its frames, unless it has to become a JPEG or PNG, which hold one.
        let count = CGImageSourceGetType(source).map { $0 as String } == type.identifier ? CGImageSourceGetCount(source) : 1
        guard let target = CGImageDestinationCreateWithURL(place as CFURL, type.identifier as CFString, count, nil) else {
            throw Problem("This Mac cannot save \(type.localizedDescription ?? "that kind of picture").")
        }
        if count > 1, let whole = CGImageSourceCopyProperties(source, nil) as? [CFString: Any] {
            CGImageDestinationSetProperties(target, playing(whole) as CFDictionary)
        }
        for index in 0..<count {
            try job.check()
            guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else { throw Problem("This picture could not be read.") }
            let stored = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
            if all {
                // All that stays is which way up it goes, how large it prints and how it plays.
                var how = playing(stored)
                for key in [kCGImagePropertyOrientation, kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] { how[key] = stored[key] }
                how[kCGImageDestinationLossyCompressionQuality] = 0.92
                CGImageDestinationAddImage(target, image, how as CFDictionary)
            } else {
                var how = stored
                how[kCGImagePropertyGPSDictionary] = nil
                if var press = stored[kCGImagePropertyIPTCDictionary] as? [CFString: Any] {
                    for key in placeKeys { press[key] = nil }
                    how[kCGImagePropertyIPTCDictionary] = press
                }
                how[kCGImageDestinationLossyCompressionQuality] = 0.92
                let details = CGImageSourceCopyMetadataAtIndex(source, index, nil).flatMap { CGImageMetadataCreateMutableCopy($0) }
                    ?? CGImageMetadataCreateMutable()
                for tag in tags(details) where isPlace(tag) { CGImageMetadataRemoveTagWithPath(details, nil, tag as CFString) }
                CGImageDestinationAddImageAndMetadata(target, image, details, how as CFDictionary)
            }
            job.progress(Double(index + 1) / Double(count))
        }
        guard CGImageDestinationFinalize(target) else { throw Problem("The picture could not be saved.") }
    }

    /// The part of a file's properties that says how a moving picture plays. It gives nothing away
    /// and has to stay, or an animation would lose its timing.
    private static func playing(_ stored: [CFString: Any]) -> [CFString: Any] {
        var kept: [CFString: Any] = [:]
        for group in [kCGImagePropertyGIFDictionary, kCGImagePropertyPNGDictionary, kCGImagePropertyHEICSDictionary, kCGImagePropertyWebPDictionary] {
            guard let inside = stored[group] as? [String: Any] else { continue }
            let timing = inside.filter { ["DelayTime", "UnclampedDelayTime", "LoopCount"].contains($0.key) }
            if !timing.isEmpty { kept[group] = timing }
        }
        return kept
    }
}
