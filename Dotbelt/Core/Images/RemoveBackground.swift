import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Cuts the subject of a picture out of its background, and saves it as a PNG.
struct RemoveBackground: EachFileTool {
    let info = ToolInfo(
        id: "remove-background", name: "Remove Background", summary: "Cut the subject out of a picture.",
        group: .images, symbol: "person.crop.rectangle", words: ["cutout", "transparent", "subject", "isolate", "erase", "mask", "png"]
    )
    let accepts: [UTType] = [.image]
    let verb = "Cut Out"
    /// Finding the subject fills memory, and the graphics chip does the work, so a few at once is plenty.
    let lanes = 4
    let doing = "Cutting out"
    let options = [
        Option(key: "background", label: "Background", kind: .pick([("clear", "Clear"), ("white", "White"), ("black", "Black")]), start: "clear"),
    ]

    func make(_ input: URL, _ job: Job) throws -> Output {
        let image = try Picture.load(input)
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do { try handler.perform([request]) } catch { throw Problem("This picture could not be searched for a subject.") }
        guard let found = request.results?.first, !found.allInstances.isEmpty else {
            throw Problem("No clear subject was found in this picture.")
        }
        job.progress(0.5)
        guard let mask = try? found.generateScaledMaskForImage(forInstances: found.allInstances, from: handler),
              let shape = RemoveBackground.shape(from: mask)
        else { throw Problem("The subject could not be cut out of this picture.") }

        // The picture is drawn through the shape of its subject, so its colours stay exactly as they were.
        let backdrop = job.settings["background"]
        let solid = backdrop == "white" || backdrop == "black"
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let canvas = try Rework.canvas(width: image.width, height: image.height, like: image, alpha: !solid)
        if solid {
            let shade: CGFloat = backdrop == "white" ? 1 : 0
            canvas.setFillColor(CGColor(srgbRed: shade, green: shade, blue: shade, alpha: 1))
            canvas.fill(whole)
        }
        canvas.clip(to: whole, mask: shape)
        canvas.draw(image, in: whole)
        guard let cut = canvas.makeImage() else { throw Problem("The subject could not be cut out of this picture.") }

        let place = job.place(like: input, "png")
        try Picture.save(cut, to: place, as: .png)
        return Output(source: input, file: place)
    }

    /// The subject's shape as a grey picture, white where the subject is.
    private static func shape(from mask: CVPixelBuffer) -> CGImage? {
        CVPixelBufferLockBaseAddress(mask, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(mask) else { return nil }
        let width = CVPixelBufferGetWidth(mask), height = CVPixelBufferGetHeight(mask), row = CVPixelBufferGetBytesPerRow(mask)
        var grey = [UInt8](repeating: 0, count: width * height)
        switch CVPixelBufferGetPixelFormatType(mask) {
        case kCVPixelFormatType_OneComponent32Float:
            for y in 0..<height {
                let line = (base + y * row).assumingMemoryBound(to: Float32.self)
                for x in 0..<width { grey[y * width + x] = UInt8(min(max(line[x], 0), 1) * 255 + 0.5) }
            }
        case kCVPixelFormatType_OneComponent8:
            for y in 0..<height {
                let line = (base + y * row).assumingMemoryBound(to: UInt8.self)
                for x in 0..<width { grey[y * width + x] = line[x] }
            }
        default:
            return nil
        }
        guard let provider = CGDataProvider(data: Data(grey) as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil, shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}
