import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Makes photos smaller by saving them again at a lower quality, and at a smaller size if asked.
struct CompressImages: EachFileTool {
    let info = ToolInfo(
        id: "compress-images", name: "Compress Images", summary: "Make photos smaller without visible loss.",
        group: .images, symbol: "arrow.down.right.and.arrow.up.left", words: ["shrink", "reduce", "smaller", "jpeg", "heic"]
    )
    let accepts: [UTType] = [.image]
    let verb = "Compress"
    let aboutSize = true
    let doing = "Compressing"
    let options = [
        Option(key: "quality", label: "Quality", kind: .pick([("high", "High"), ("balanced", "Balanced"), ("small", "Small")]), start: "balanced"),
        Option(
            key: "format", label: "Save as",
            kind: .pick([("same", "Same"), ("jpeg", "JPEG"), ("heic", "HEIC")] + (WebP.available ? [("webp", "WebP")] : [])), start: "same",
            hint: "PNG and TIFF pictures shrink most when saved as JPEG or HEIC."
        ),
        Option(
            key: "side", label: "Longest side",
            kind: .pick([("0", "Original"), ("4000", "4000 px"), ("2560", "2560 px"), ("1920", "1920 px"), ("1280", "1280 px")]),
            start: "0"
        ),
    ]

    func lanes(for job: Job) -> Int {
        ImageKinds.lanes(writing: job.settings["format"] == "heic" ? [.heic] : job.inputs.map(\.kind))
    }

    func make(_ input: URL, _ job: Job) throws -> Output {
        guard let source = CGImageSourceCreateWithURL(input as CFURL, nil), let from = CGImageSourceGetType(source) as String?,
              CGImageSourceGetCount(source) > 0
        else { throw Problem("This is not a picture that can be opened.") }

        let quality: Double
        switch job.settings["quality"] {
        case "high": quality = 0.82
        case "small": quality = 0.42
        default: quality = 0.64
        }
        var type = UTType(from) ?? .jpeg
        switch job.settings["format"] {
        case "jpeg": type = .jpeg
        case "heic": type = .heic
        case "webp" where WebP.available: type = .webP
        default:
            // Kinds that cannot be written back are saved as JPEG.
            if !ImageKinds.writable.contains(type) { type = .jpeg }
        }

        let place = job.place(like: input, ImageKinds.ending(type, like: input))
        let side = job.settings.whole("side")
        if type == .webP {
            // macOS does not write WebP; the library that comes with the app does.
            try WebP.save(
                try Picture.load(input, longest: side > 0 ? side : nil), to: place, quality: quality, details: Rework.details(of: source)
            )
        } else {
            guard let target = CGImageDestinationCreateWithURL(place as CFURL, type.identifier as CFString, 1, nil) else {
                throw Problem("This Mac cannot save \(type.localizedDescription ?? "that kind of picture").")
            }
            var how: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
            if side > 0 { how[kCGImageDestinationImageMaxPixelSize] = side }
            CGImageDestinationAddImageFromSource(target, source, 0, how as CFDictionary)
            guard CGImageDestinationFinalize(target) else {
                try? FileManager.default.removeItem(at: place)
                throw Problem("The picture could not be saved.")
            }
        }

        // When saving again made it no smaller, keep the original's bytes instead.
        if side == 0, type.identifier == from, place.bytes >= input.bytes {
            try? FileManager.default.removeItem(at: place)
            try FileManager.default.copyItem(at: input, to: place)
            return Output(source: input, file: place, note: "Already as small as it gets")
        }
        return Output(source: input, file: place)
    }
}
