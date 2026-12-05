import AppKit
import CoreImage
import Vision

/// Makes QR codes, and reads QR codes and barcodes in pictures.
enum QRCode {
    /// The squares of the code for `text`, without any border: true is dark. Nil when the text is too
    /// long to fit in a code. `correction` is L, M, Q or H: how much of the code may be damaged and
    /// still read.
    static func squares(_ text: String, correction: String = "M") -> (side: Int, dark: [Bool])? {
        guard !text.isEmpty, let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue(correction, forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage, !output.extent.isEmpty else { return nil }
        let width = Int(output.extent.width), height = Int(output.extent.height)
        var pixels = [UInt8](repeating: 0, count: width * height)
        guard let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ), let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // The generator leaves a white border; keep only the code itself.
        var left = width, right = -1, top = height, bottom = -1
        for y in 0..<height {
            for x in 0..<width where pixels[y * width + x] < 128 {
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
            }
        }
        guard right >= left, right - left == bottom - top else { return nil }
        let side = right - left + 1
        var dark = [Bool](repeating: false, count: side * side)
        for y in 0..<side {
            for x in 0..<side { dark[y * side + x] = pixels[(top + y) * width + left + x] < 128 }
        }
        return (side, dark)
    }

    /// The code as a picture about `pixels` wide: black squares on white, with the clear border of four
    /// squares that readers expect.
    static func image(_ text: String, correction: String = "M", pixels: Int = 1024) -> CGImage? {
        guard let code = squares(text, correction: correction) else { return nil }
        let border = 4, across = code.side + border * 2
        let step = max(pixels / across, 1), size = step * across
        guard let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        for y in 0..<code.side {
            for x in 0..<code.side where code.dark[y * code.side + x] {
                context.fill(CGRect(x: (x + border) * step, y: size - (y + border + 1) * step, width: step, height: step))
            }
        }
        return context.makeImage()
    }

    /// What the QR codes and barcodes in a picture say.
    static func read(_ url: URL) throws -> [String] {
        let image = try Picture.load(url, longest: 4000)
        let request = VNDetectBarcodesRequest()
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.payloadStringValue }
    }

    /// The text of a code that joins a Wi-Fi network when scanned.
    static func wifi(name: String, password: String) -> String {
        func safe(_ text: String) -> String {
            text.reduce(into: "") { $0 += #"\;,:""#.contains($1) ? #"\"# + String($1) : String($1) }
        }
        return "WIFI:T:\(password.isEmpty ? "nopass" : "WPA");S:\(safe(name));P:\(safe(password));;"
    }
}
