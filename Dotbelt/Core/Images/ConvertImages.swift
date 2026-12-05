import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Saves pictures as another kind of file, the right way up and with their details kept.
struct ConvertImages: EachFileTool {
    let info = ToolInfo(
        id: "convert-images", name: "Convert Images", summary: "Save pictures as JPEG, PNG, HEIC, WebP or TIFF.",
        group: .images, symbol: "arrow.left.arrow.right", words: ["format", "change", "export", "jpg", "png", "heic", "tiff", "webp"]
    )
    let accepts: [UTType] = [.image]
    let verb = "Convert"
    let aboutSize = true
    let doing = "Converting"
    let options: [Option]

    /// A kind of picture on offer. `lossy` kinds give up some detail to be smaller.
    private struct Kind {
        let value: String, label: String, type: UTType, lossy: Bool
    }

    /// The kinds that can be written. WebP is only offered where it can be.
    private static let kinds = [
        Kind(value: "jpeg", label: "JPEG", type: .jpeg, lossy: true), Kind(value: "png", label: "PNG", type: .png, lossy: false),
        Kind(value: "heic", label: "HEIC", type: .heic, lossy: true), Kind(value: "webp", label: "WebP", type: .webP, lossy: true),
        Kind(value: "tiff", label: "TIFF", type: .tiff, lossy: false),
    ].filter { ImageKinds.writable.contains($0.type) }

    init() {
        let lossy = Set(ConvertImages.kinds.filter(\.lossy).map(\.value))
        options = [
            Option(key: "format", label: "Save as", kind: .pick(ConvertImages.kinds.map { ($0.value, $0.label) }), start: "jpeg"),
            Option(
                key: "quality", label: "Quality", kind: .slider(10...100, step: 5, unit: "%"), start: "85",
                hint: "Lower makes a smaller file with less detail.",
                when: { lossy.contains($0["format"]) && !($0["format"] == "webp" && $0.flag("lossless")) }
            ),
            Option(
                key: "lossless", label: "Lossless", kind: .toggle, start: "no",
                hint: "Keeps every pixel exactly. The file is larger.", when: { $0["format"] == "webp" }
            ),
        ]
    }

    func lanes(for job: Job) -> Int {
        ImageKinds.lanes(writing: [ConvertImages.kinds.first { $0.value == job.settings["format"] }?.type])
    }

    func make(_ input: URL, _ job: Job) throws -> Output {
        guard let kind = ConvertImages.kinds.first(where: { $0.value == job.settings["format"] }) ?? ConvertImages.kinds.first else {
            throw Problem("This Mac cannot save pictures.")
        }
        let opened = try Rework.open(input)
        let place = job.place(like: input, ImageKinds.ending(kind.type, like: input))
        let asked = job.settings.number("quality")
        try Rework.save(
            opened.image, from: opened, to: place, as: kind.type, quality: asked > 0 ? min(asked, 100) / 100 : 0.85,
            lossless: kind.type == .webP && job.settings.flag("lossless")
        )
        return Output(source: input, file: place)
    }
}
