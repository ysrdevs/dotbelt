import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Hides parts of a picture for good: each box given is blurred, broken into large squares or covered
/// by a black block, in the picture's own pixels, and nothing outside the boxes is touched. It can
/// also find what is likely to want hiding: every line of writing in a picture, and every face.
///
/// The hiding itself is Blur Faces' own: that tool is handed the boxes as if they were faces it had
/// found, and what it makes is kept inside the boxes alone. (Blur Faces hides a little more than a
/// face and lets a blur fade out at its edge, which is right for a face and wrong for a line of
/// writing, whose first and last letters would show through.)
enum Redaction {
    /// The ways to hide a part of a picture, as Blur Faces offers them.
    static let styles = [("blur", "Blur"), ("pixels", "Pixels"), ("block", "Block")]

    /// A line of writing found in a picture: what it says, and the box round it in the picture's
    /// own pixels, measured from the top left.
    struct Line {
        let text: String
        let box: CGRect
    }

    /// The picture with every box hidden. The boxes are in the picture's own pixels, measured from
    /// the top left; any part of one that lies off the picture is left out. `amount`, from 10 to 100,
    /// is how little is left to make out under a blur or squares: a line of writing wants it high,
    /// since what is enough to hide a face still leaves short words to be guessed at. `workroom` is
    /// where the picture is laid while Blur Faces works on it; nothing is left there afterwards.
    static func hidden(
        _ boxes: [CGRect], in image: CGImage, style: String, amount: Double = 100, workroom: URL = FileManager.default.temporaryDirectory
    ) throws -> CGImage {
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let kept = boxes.map { $0.integral.intersection(whole) }.filter { !$0.isNull && $0.width >= 1 && $0.height >= 1 }
        guard !kept.isEmpty else { return image }

        let folder = workroom.appendingPathComponent("Redaction " + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // A TIFF keeps every pixel as it is, whatever kind of picture this came from.
        let copy = folder.appendingPathComponent("picture.tiff")
        try Picture.save(image, to: copy, as: .tiff)
        let settings = Settings(for: BlurFaces().options, ["style": style, "amount": String(min(max(amount, 10), 100))])
        let job = Job(inputs: [copy], settings: settings, folder: folder.appendingPathComponent("hidden", isDirectory: true))
        let made = try BlurFaces(finder: { _ in kept }).make(copy, job)
        guard let file = made.file, let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let covered = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              covered.width == image.width, covered.height == image.height
        else { throw Problem("This picture could not be worked on.") }

        // The picture as it was, with what Blur Faces made laid over it inside the boxes and nowhere else.
        let canvas = try Rework.canvas(width: image.width, height: image.height, like: image, alpha: Rework.hasAlpha(image))
        canvas.interpolationQuality = .none
        canvas.setBlendMode(.copy)
        canvas.draw(image, in: whole)
        // A canvas counts up from the bottom.
        canvas.clip(to: kept.map { CGRect(x: $0.minX, y: whole.height - $0.maxY, width: $0.width, height: $0.height) })
        canvas.draw(covered, in: whole)
        guard let hidden = canvas.makeImage() else { throw Problem("This picture is too large to work on.") }
        return hidden
    }

    /// Saves a copy of the picture at `source` with the boxes hidden. The copy is the same kind of
    /// picture and keeps the details stored in the file.
    static func save(
        _ boxes: [CGRect], of source: URL, to place: URL, style: String, amount: Double = 100, workroom: URL = FileManager.default.temporaryDirectory
    ) throws {
        guard place.standardizedFileURL.path != source.standardizedFileURL.path else { throw Problem("The copy needs a place of its own.") }
        let opened = try Rework.open(source)
        let made = try hidden(boxes, in: opened.image, style: style, amount: amount, workroom: workroom)
        try Rework.save(made, from: opened, to: place, as: opened.kindToKeep)
    }

    /// Every line of writing Vision reads in a picture, from the top down, each with a box a little
    /// larger than its letters.
    static func lines(in image: CGImage) throws -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // Names and numbers are read as they stand, not turned into likelier words.
        request.usesLanguageCorrection = false
        do { try VNImageRequestHandler(cgImage: image, options: [:]).perform([request]) } catch {
            throw Problem("This picture could not be searched for writing.")
        }
        let wide = CGFloat(image.width), tall = CGFloat(image.height), whole = CGRect(x: 0, y: 0, width: wide, height: tall)
        var found: [Line] = []
        for line in request.results ?? [] {
            guard let best = line.topCandidates(1).first else { continue }
            // Vision measures from the bottom left, in shares of the picture.
            let box = line.boundingBox
            let letters = CGRect(x: box.minX * wide, y: (1 - box.maxY) * tall, width: box.width * wide, height: box.height * tall)
            let grown = letters.insetBy(dx: -max(letters.height * 0.12, 2), dy: -max(letters.height * 0.12, 2)).integral.intersection(whole)
            if !grown.isNull, grown.width >= 1, grown.height >= 1 { found.append(Line(text: best.string, box: grown)) }
        }
        return found.sorted { $0.box.minY != $1.box.minY ? $0.box.minY < $1.box.minY : $0.box.minX < $1.box.minX }
    }

    /// A box round every face Vision finds in a picture, taking in the hair, ears and chin as Blur
    /// Faces does.
    static func faces(in image: CGImage) throws -> [CGRect] {
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        return try BlurFaces.faces(in: image).map { BlurFaces.widened($0).integral.intersection(whole) }.filter { !$0.isNull && $0.width >= 1 && $0.height >= 1 }
    }
}
