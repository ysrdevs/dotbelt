import Foundation
import ImageIO
import UniformTypeIdentifiers

func checkImages() {
    section("Images")
    checkShelf(ImagesShelf.tools, .images)

    // Compress Images
    do {
        let photo = Fixture.photo("compress-a.jpg"), flat = Fixture.photo("compress-b.png", width: 800, height: 600, kind: .png)
        let made = run(CompressImages(), [photo, flat])
        check(made.count == 2 && made.allSatisfy { !$0.failed }, "Compress Images makes a file for each picture")
        if let file = made.first?.file {
            print("     \(Bytes.text(photo.bytes)) became \(Bytes.text(file.bytes))")
            check(file.bytes < photo.bytes * 7 / 10, "a noisy JPEG comes out at least 30% smaller")
            check(file.pathExtension == "jpg" && Picture.size(file)?.width == 1600, "it is still a JPEG of the same dimensions")
        }
        check(FileManager.default.fileExists(atPath: photo.path), "the original is still there")
        let small = run(CompressImages(), [photo], ["side": "1280", "format": "heic"])
        check(small.first?.file?.pathExtension == "heic" && Picture.size(small[0].file!)?.width == 1280, "it can save as HEIC at 1280 pixels")
        let broken = Fixture.text("not-a-picture.jpg", "hello")
        let mixed = run(CompressImages(), [broken, photo])
        check(mixed.count == 2 && mixed[0].failed && !mixed[1].failed, "a broken file fails by itself and the rest carry on")
    }

    checkConvert()
    checkResize()
    checkRotate()
    checkRemoveBackground()
    checkRemoveMetadata()
    checkCrop()
    checkWatermark()
    checkBlurFaces()
    checkMakeIcons()
    checkBeautifyScreenshot()
    checkRedaction()
}

private func checkConvert() {
    section("Convert Images")
    let tool = ConvertImages()
    // Taken with the camera on its side: stored 1600 wide, shown 1200 wide.
    let photo = Fixture.photo("convert-a.jpg", gps: true, turn: 6)
    let before = try? Data(contentsOf: photo)

    let choices: [String] = { if case .pick(let all) = tool.options[0].kind { return all.map(\.0) } else { return [] } }()
    print("     choices: \(choices.joined(separator: ", "))")
    check(choices == ["jpeg", "png", "heic"] + (WebP.available ? ["webp"] : []) + ["tiff"], "Convert Images offers JPEG, PNG, HEIC and TIFF, and WebP where it can be written")
    check(choices.contains("webp") == ImageKinds.writable.contains(.webP), "WebP is offered only if this Mac can write it (here it \(ImageKinds.writable.contains(.webP) ? "can" : "cannot"))")
    let shown = { (format: String) in tool.options[1].when?(Settings(["format": format])) ?? true }
    check(shown("jpeg") && shown("heic") && !shown("png") && !shown("tiff"), "the quality slider shows for JPEG and HEIC and hides for PNG and TIFF")

    let png = run(tool, [photo], ["format": "png"]).first
    if let file = png?.file, let was = Pixels(photo), let now = Pixels(file, upright: false) {
        check(file.lastPathComponent == "convert-a.png" && kind(file) == .png, "a JPEG becomes a PNG with the same name")
        check(now.width == 1200 && now.height == 1600 && turn(file) == 1, "a photo taken sideways comes out upright in its pixels, 1200 by 1600")
        print("     furthest any colour moved from the original: \(now.furthest(from: was)) of 255")
        check(now.furthest(from: was) <= 1, "it is the same picture, pixel for pixel, the right way up")
        check(place(file) == 51.5007 && camera(file) == "Dotbelt" && taken(file) == "2026:01:02 03:04:05", "the place, camera and date are kept")
    } else {
        check(false, "a JPEG becomes a PNG")
    }

    for (format, type) in [("jpeg", UTType.jpeg), ("heic", .heic), ("tiff", .tiff)] {
        let made = run(tool, [photo], ["format": format]).first?.file
        let good = made.map { kind($0) == type && Picture.size($0)?.width == 1200 && turn($0) == 1 && place($0) == 51.5007 && camera($0) == "Dotbelt" } ?? false
        check(good, "it saves \(format.uppercased()) upright with its details kept")
    }

    let fine = run(tool, [photo], ["format": "jpeg", "quality": "95"]).first?.file, rough = run(tool, [photo], ["format": "jpeg", "quality": "30"]).first?.file
    if let fine, let rough {
        print("     quality 95: \(Bytes.text(fine.bytes)), quality 30: \(Bytes.text(rough.bytes))")
        check(rough.bytes < fine.bytes / 2, "a lower quality makes a JPEG less than half the size")
    } else {
        check(false, "the quality can be chosen")
    }

    // The corners of this one can be seen through.
    let clear = Fixture.photo("convert-clear.png", width: 800, height: 600, kind: .png, alpha: true)
    if let file = run(tool, [clear], ["format": "jpeg"]).first?.file, let now = Pixels(file) {
        print("     corner of the JPEG: \(now[2, 2]), middle: \(now[400, 300])")
        check(now[2, 2].allSatisfy { $0 >= 250 } && now[797, 597].allSatisfy { $0 >= 250 }, "a see-through picture saved as JPEG has white corners, not black")
        check(now[400, 300][0] < 240, "and the picture itself is still there")
    } else {
        check(false, "a see-through picture can be saved as JPEG")
    }
    if let file = run(tool, [clear], ["format": "tiff"]).first?.file, let now = Pixels(file) {
        check(now[2, 2][3] == 0 && now[400, 300][3] == 255, "saved as TIFF it can still be seen through")
    } else {
        check(false, "a see-through picture can be saved as TIFF")
    }

    let mixed = run(tool, [Fixture.text("convert-not.jpg", "hello"), photo], ["format": "png"])
    check(mixed.count == 2 && mixed[0].failed && !mixed[1].failed, "a file that is not a picture fails by itself")
    check(before != nil && (try? Data(contentsOf: photo)) == before, "the original is unchanged")
}

private func checkResize() {
    section("Resize Images")
    let tool = ResizeImages()
    let photo = Fixture.photo("resize-a.jpg")
    let before = try? Data(contentsOf: photo)
    /// The size a 1600 by 1200 photo comes out at, or nil if it fails.
    func sized(_ changes: [String: String]) -> String? {
        guard let made = run(tool, [photo], changes).first, !made.failed, let file = made.file, let size = Picture.size(file) else { return nil }
        return "\(size.width)x\(size.height)"
    }

    let half = run(tool, [photo]).first
    check(half?.file.map { size(of: $0) } == "800x600" && half?.note == "800 × 600", "Resize Images halves a 1600 by 1200 photo to 800 by 600")
    check(half?.file.map { kind($0) == .jpeg && $0.pathExtension == "jpg" } == true, "it is still a JPEG")
    check(sized(["by": "side", "side": "1000"]) == "1000x750", "a longest side of 1000 gives 1000 by 750")
    check(sized(["by": "exact", "width": "500", "height": "500"]) == "500x375", "an exact 500 by 500 fits inside without stretching: 500 by 375")
    check(sized(["by": "exact", "width": "500", "height": "500", "stretch": "yes"]) == "500x500", "with stretching allowed it is 500 by 500")
    check(sized(["by": "exact", "width": "400", "height": ""]) == "400x300", "a width alone keeps the shape: 400 by 300")
    check(sized(["by": "exact", "width": "", "height": "300"]) == "400x300", "a height alone does too")

    let same = run(tool, [photo], ["percent": "150"]).first
    check(same?.file.map { size(of: $0) } == "1600x1200" && same?.file.flatMap { try? Data(contentsOf: $0) } == before, "150% without leave to enlarge passes the photo on untouched")
    print("     its note: \(same?.note ?? "")")
    check(sized(["percent": "150", "larger": "yes"]) == "2400x1800", "150% with enlarging allowed gives 2400 by 1800")
    check(sized(["by": "side", "side": "5000"]) == "1600x1200" && sized(["by": "side", "side": "2000", "larger": "yes"]) == "2000x1500", "a longest side beyond its own only enlarges when allowed")
    check(sized(["by": "exact", "width": "3000", "height": "3000"]) == "1600x1200", "an exact size beyond its own does not enlarge it either")
    check(sized(["by": "exact", "width": "2000", "height": "600", "stretch": "yes"]) == "1600x600", "stretching never makes a side longer than it was")
    check(sized(["by": "exact", "width": "2000", "height": "600", "stretch": "yes", "larger": "yes"]) == "2000x600", "unless enlarging is allowed")

    let tiny = try? ResizeImages.size(from: (width: 3, height: 1000), Settings(for: tool.options, ["percent": "10"]))
    check(tiny?.width == 1 && tiny?.height == 100, "no side ever shrinks to nothing")

    let sideways = Fixture.photo("resize-turned.jpg", gps: true, turn: 6)
    if let file = run(tool, [sideways]).first?.file, let was = Pixels(sideways), let now = Pixels(file, upright: false) {
        check(now.width == 600 && now.height == 800 && turn(file) == 1, "a photo taken sideways comes out upright, 600 by 800")
        check(place(file) == 51.5007 && camera(file) == "Dotbelt", "and keeps its place and camera")
        let apart = [(0.15, 0.15), (0.85, 0.15), (0.15, 0.85), (0.85, 0.85)].map { was.patch($0.0, $0.1).apart(from: now.patch($0.0, $0.1)) }
        print("     colour near each corner against the original, furthest apart: \(apart.max() ?? 255) of 255")
        check((apart.max() ?? 255) <= 6, "and shows the same picture, smaller")
    } else {
        check(false, "a photo taken sideways can be resized")
    }

    let clear = Fixture.photo("resize-clear.png", width: 800, height: 600, kind: .png, alpha: true)
    if let file = run(tool, [clear]).first?.file, let now = Pixels(file) {
        check(kind(file) == .png && now.width == 400 && now[1, 1][3] == 0 && now[200, 150][3] == 255, "a see-through PNG stays a see-through PNG")
    } else {
        check(false, "a PNG can be resized")
    }
    for (name, type) in [("resize-b.heic", UTType.heic), ("resize-b.tiff", .tiff)] {
        let made = run(tool, [Fixture.photo(name, width: 800, height: 600, kind: type)]).first?.file
        check(made.map { kind($0) == type && size(of: $0) == "400x300" } == true, "\(type.preferredFilenameExtension?.uppercased() ?? "") stays \(type.preferredFilenameExtension?.uppercased() ?? "")")
    }

    // Sixteen bits to a colour, in the wider range of colour that newer screens and cameras have.
    if let file = run(tool, [deep("resize-deep.png")]).first?.file {
        let depth = details(file)[kCGImagePropertyDepth] as? Int, colour = details(file)[kCGImagePropertyProfileName] as? String
        print("     a 16-bit Display P3 picture comes out \(depth ?? 0)-bit, \(colour ?? "no profile")")
        check(size(of: file) == "200x150" && depth == 16 && colour?.contains("P3") == true, "a picture with deep, wide colour keeps it")
    } else {
        check(false, "a picture with deep, wide colour can be resized")
    }

    // Lines one pixel wide. Scaled down carelessly they turn into stripes and blotches; scaled well
    // they blend into an even grey.
    if let file = run(tool, [stripes("resize-stripes.png")], ["percent": "25"]).first?.file, let now = Pixels(file) {
        let greys = stride(from: 5, to: now.width - 5, by: 7).flatMap { x in stride(from: 5, to: now.height - 5, by: 7).map { y in now[x, y][0] } }
        print("     fine lines scaled to a quarter: every sample between \(greys.min() ?? 0) and \(greys.max() ?? 0) of 255")
        check(now.width == 500 && (greys.min() ?? 0) > 110 && (greys.max() ?? 255) < 146, "scaling is smooth: fine lines blend to an even grey")
    } else {
        check(false, "fine lines can be resized")
    }

    // A kind this Mac can open but not save.
    if !ImageKinds.writable.contains(.webP) {
        let made = run(tool, [dot("resize-dot.webp")], ["percent": "200", "larger": "yes"]).first?.file
        check(made.map { kind($0) == .png && $0.pathExtension == "png" && size(of: $0) == "2x2" } == true, "a see-through WebP, which this Mac cannot save, is resized into a PNG")
    }

    let wrong = run(tool, [photo], ["by": "side", "side": "big"]).first
    check(wrong?.failed == true && wrong?.note.contains("whole number") == true, "a longest side that is not a number is refused in plain words")
    check(run(tool, [photo], ["by": "exact", "width": "", "height": ""]).first?.failed == true, "an exact size with nothing typed is refused")
    check(run(tool, [Fixture.text("resize-not.png", "hello")]).first?.failed == true, "a file that is not a picture fails")
    check(before != nil && (try? Data(contentsOf: photo)) == before, "the original is unchanged")
}

private func checkRotate() {
    section("Rotate & Flip Images")
    let tool = RotateImages()
    // Red at the top left, green top right, blue bottom left, yellow bottom right.
    let quarters = corners("rotate-corners.png")
    let before = try? Data(contentsOf: quarters)
    /// The colours at the four corners after a turn and a flip: top left, top right, bottom left, bottom right.
    func look(_ changes: [String: String]) -> String? {
        guard let file = run(tool, [quarters], changes).first?.file, let now = Pixels(file, upright: false) else { return nil }
        let (w, h) = (now.width, now.height)
        return "\(w)x\(h) " + [now[5, 5], now[w - 6, 5], now[5, h - 6], now[w - 6, h - 6]].map(name).joined(separator: " ")
    }
    print("     as drawn, 300x200: red green blue yellow")
    check(look(["turn": "right"]) == "200x300 blue red yellow green", "Rotate turns 90° right: the left edge becomes the top")
    check(look(["turn": "left"]) == "200x300 green yellow red blue", "it turns 90° left: the right edge becomes the top")
    check(look(["turn": "half"]) == "300x200 yellow blue green red", "it turns 180°")
    check(look(["turn": "none", "flip": "sideways"]) == "300x200 green red yellow blue", "it flips sideways without turning")
    check(look(["turn": "none", "flip": "upside"]) == "300x200 blue yellow red green", "it flips upside down without turning")
    check(look(["turn": "right", "flip": "sideways"]) == "200x300 red blue green yellow", "it turns, then flips")

    // Every pixel of a detailed picture must land exactly where a quarter turn puts it.
    let detailed = Fixture.photo("rotate-detailed.png", width: 400, height: 300, kind: .png)
    if let file = run(tool, [detailed], ["turn": "right"]).first?.file, let was = Pixels(detailed), let now = Pixels(file, upright: false) {
        var wrong = 0
        for y in 0..<was.height { for x in 0..<was.width where was[x, y] != now[was.height - 1 - y, x] { wrong += 1 } }
        print("     pixels out of place after a quarter turn of a PNG: \(wrong) of \(was.width * was.height)")
        check(kind(file) == .png && now.width == 300 && now.height == 400 && wrong == 0, "a PNG is turned without changing a single pixel")
    } else {
        check(false, "a PNG can be turned")
    }

    let sideways = Fixture.photo("rotate-turned.jpg", gps: true, turn: 6)
    if let file = run(tool, [sideways], ["turn": "right"]).first?.file, let was = Pixels(sideways), let now = Pixels(file, upright: false) {
        // Shown upright the photo is 1200 by 1600; a further turn to the right lays it 1600 by 1200.
        check(now.width == 1600 && now.height == 1200 && turn(file) == 1 && kind(file) == .jpeg, "a photo taken sideways is turned from how it is shown, and stays a JPEG")
        // A spot this far across and down the photo is, after the turn, as far down and as far from the right.
        let apart = [(0.15, 0.15), (0.85, 0.15), (0.15, 0.85), (0.85, 0.85)].map { was.patch($0.0, $0.1).apart(from: now.patch(1 - $0.1, $0.0)) }
        print("     colour near each corner followed across the turn, furthest apart: \(apart.max() ?? 255) of 255")
        check((apart.max() ?? 255) <= 6, "the pixels themselves are turned, not just a note in the file")
        check(place(file) == 51.5007 && camera(file) == "Dotbelt", "its place and camera are kept")
    } else {
        check(false, "a photo taken sideways can be turned")
    }

    if !ImageKinds.writable.contains(.webP) {
        let made = run(tool, [dot("rotate-dot.webp")], ["turn": "half"]).first?.file
        check(made.map { kind($0) == .png && $0.lastPathComponent == "rotate-dot.png" } == true, "a see-through WebP, which this Mac cannot save, is turned into a PNG")
    }

    let nothing = run(tool, [quarters], ["turn": "none", "flip": "none"]).first
    check(nothing?.failed == true && nothing?.note.contains("Choose") == true, "no turn and no flip is refused in plain words")
    check(run(tool, [Fixture.text("rotate-not.png", "hello")]).first?.failed == true, "a file that is not a picture fails")
    check(before != nil && (try? Data(contentsOf: quarters)) == before, "the original is unchanged")
}

private func checkRemoveBackground() {
    section("Remove Background")
    let tool = RemoveBackground()
    // A shaded red ball, 500 across, on a plain pale wall with a shadow under it.
    let ball = subject("background-ball.jpg", kind: .jpeg)
    let before = try? Data(contentsOf: ball)

    let cut = run(tool, [ball]).first
    if let file = cut?.file, let was = Pixels(ball), let now = Pixels(file) {
        check(file.lastPathComponent == "background-ball.png" && kind(file) == .png && now.width == 1200 && now.height == 900, "Remove Background saves a PNG of the same size")
        print("     corner: \(now[10, 10]), on the ball: \(now[700, 500]) (was \(was[700, 500])), in the shadow: \(now[610, 740])")
        check(now[10, 10][3] == 0 && now[1190, 890][3] == 0 && now[600, 100][3] == 0, "the wall is gone: the corners can be seen through")
        check(now[700, 500][3] == 255 && zip(now[700, 500], was[700, 500]).allSatisfy { abs($0 - $1) <= 2 }, "the ball is still there, in its own colours")
        var solid = 0
        for y in stride(from: 0, to: now.height, by: 4) { for x in stride(from: 0, to: now.width, by: 4) where now[x, y][3] > 127 { solid += 1 } }
        let share = Double(solid) / Double((now.width / 4) * (now.height / 4))
        print("     share of the picture kept: \(Int(share * 100))% (the ball covers 18%)")
        check(share > 0.14 && share < 0.24, "what is kept is the ball and little else")
    } else {
        print("     \(cut?.note ?? "no result")")
        check(false, "Remove Background finds the ball in a drawn picture")
    }
    for (choice, shade) in [("white", 255), ("black", 0)] {
        if let file = run(tool, [ball], ["background": choice]).first?.file, let was = Pixels(ball), let now = Pixels(file) {
            let corner = now[10, 10]
            check(corner == [shade, shade, shade, 255] && zip(now[700, 500], was[700, 500]).allSatisfy { abs($0 - $1) <= 2 }, "the background can be \(choice)")
        } else {
            check(false, "the background can be \(choice)")
        }
    }
    let sideways = subject("background-turned.jpg", kind: .jpeg, turn: 6)
    let upright = run(tool, [sideways]).first?.file
    check(upright.map { size(of: $0) == "900x1200" && turn($0) == 1 } == true, "a photo taken sideways comes out upright")

    let plain = run(tool, [flat("background-plain.png")]).first
    check(plain?.failed == true && plain?.note == "No clear subject was found in this picture.", "a picture of nothing but one colour is refused: no clear subject")
    check(run(tool, [Fixture.text("background-not.png", "hello")]).first?.failed == true, "a file that is not a picture fails")
    check(before != nil && (try? Data(contentsOf: ball)) == before, "the original is unchanged")
}

private func checkRemoveMetadata() {
    section("Remove Metadata")
    let tool = RemoveMetadata()
    let photo = Fixture.photo("metadata-a.jpg", gps: true, turn: 6)
    let before = try? Data(contentsOf: photo)
    check(place(photo) == 51.5007 && camera(photo) == "Dotbelt" && taken(photo) != nil && turn(photo) == 6, "the photo to clean has a place, a camera, a date and was taken sideways")

    if let file = run(tool, [photo]).first?.file {
        print("     left in the JPEG: \(groups(file))")
        check(place(file) == nil && details(file)[kCGImagePropertyGPSDictionary] == nil, "Remove Metadata takes the place out of a JPEG")
        check(camera(file) == nil && taken(file) == nil, "and the camera and the date")
        check(kind(file) == .jpeg && turn(file) == 6 && size(of: file) == "1200x1600", "it is still a JPEG, the same size and the right way up")
        check(Pixels(file, upright: false)?.bytes == Pixels(photo, upright: false)?.bytes, "the JPEG was not compressed again: every pixel is identical")
    } else {
        check(false, "Remove Metadata cleans a JPEG")
    }
    if let file = run(tool, [photo], ["what": "place"]).first?.file {
        check(place(file) == nil && details(file)[kCGImagePropertyGPSDictionary] == nil, "removing only the location takes the place out")
        check(camera(file) == "Dotbelt" && taken(file) == "2026:01:02 03:04:05" && turn(file) == 6, "and keeps the camera, the date and the way up")
        check(Pixels(file, upright: false)?.bytes == Pixels(photo, upright: false)?.bytes, "again without compressing the JPEG")
    } else {
        check(false, "Remove Metadata takes only the location out of a JPEG")
    }

    // A photo with more in it: a town and keywords from a picture desk, a lens, a serial number, the
    // notes Apple's cameras add, and the name of the app that made it.
    for type in [UTType.jpeg, .heic, .png, .tiff] {
        let name = type.preferredFilenameExtension ?? ""
        let full = loaded("metadata-full.\(name)", kind: type)
        let had = groups(full)
        if let file = run(tool, [full]).first?.file {
            let left = details(file)
            print("     \(name): had \(had)")
            print("     \(name): left \(groups(file))")
            let gone = left[kCGImagePropertyGPSDictionary] == nil && left[kCGImagePropertyIPTCDictionary] == nil
                && left[kCGImagePropertyMakerAppleDictionary] == nil && camera(file) == nil && taken(file) == nil
                && entry(file, kCGImagePropertyExifDictionary, kCGImagePropertyExifLensModel) == nil
                && entry(file, kCGImagePropertyExifDictionary, kCGImagePropertyExifBodySerialNumber) == nil
                && entry(file, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFSoftware) == nil
                && entry(file, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFArtist) == nil
                && entry(file, kCGImagePropertyPNGDictionary, kCGImagePropertyPNGAuthor) == nil
            check(gone && tags(file).allSatisfy { !$0.hasPrefix("dc:") && !$0.hasPrefix("photoshop:") && !$0.hasPrefix("xmp:") }, "everything goes from a \(name.uppercased()) with a great deal in it")
            check(kind(file) == type && turn(file) == 6 && size(of: file) == "600x800", "it stays a \(name.uppercased()), the same size and the right way up")
            if let was = Pixels(full, upright: false), let now = Pixels(file, upright: false) {
                let moved = now.furthest(from: was), drift = now.drift(from: was)
                print("     \(name): furthest any colour moved: \(moved) of 255, on average \(String(format: "%.2f", drift))")
                check(type == .heic ? drift < 2 : moved == 0, type == .heic ? "the HEIC is saved again at high quality, and looks the same" : "its pixels are identical")
            }
        } else {
            check(false, "everything goes from a \(name.uppercased())")
        }
        if let file = run(tool, [full], ["what": "place"]).first?.file {
            let press = details(file)[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]
            check(details(file)[kCGImagePropertyGPSDictionary] == nil && press[kCGImagePropertyIPTCCity] == nil && press[kCGImagePropertyIPTCCountryPrimaryLocationName] == nil,
                  "removing only the location from a \(name.uppercased()) takes out the place and the town")
            check(camera(file) == "Dotbelt" && taken(file) != nil && press[kCGImagePropertyIPTCKeywords] != nil
                && entry(file, kCGImagePropertyExifDictionary, kCGImagePropertyExifLensModel) != nil && turn(file) == 6,
                  "and keeps the camera, date, lens and keywords")
        } else {
            check(false, "the location alone goes from a \(name.uppercased())")
        }
    }

    // Kinds that are seen less often must not be turned away for the way they are written.
    for type in ["com.microsoft.bmp", "com.compuserve.gif", "public.jpeg-2000", "public.avif"].compactMap({ UTType($0) }) where ImageKinds.writable.contains(type) {
        let name = "metadata-other.\(type.preferredFilenameExtension ?? "img")"
        let made = run(tool, [Fixture.photo(name, width: 400, height: 300, kind: type, gps: true)]).first
        print("     \(name): \(made?.note ?? "") left \(made?.file.map { groups($0) } ?? "nothing")")
        check(made?.failed == false && made?.file.map { place($0) == nil && camera($0) == nil && taken($0) == nil && kind($0) == type && size(of: $0) == "400x300" } == true,
              "\(type.preferredFilenameExtension?.uppercased() ?? "") pictures are cleaned and stay the kind they were")
    }

    // A photo held the usual way has nothing to say about which way up it goes.
    let level = Fixture.photo("metadata-level.jpg", width: 400, height: 300, gps: true)
    if let file = run(tool, [level]).first?.file {
        print("     left in a JPEG taken the right way up: \(groups(file))")
        check(place(file) == nil && camera(file) == nil && taken(file) == nil && entry(file, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation) == nil
            && Pixels(file, upright: false)?.bytes == Pixels(level, upright: false)?.bytes, "a JPEG taken the right way up is cleaned to nothing at all, pixels untouched")
    } else {
        check(false, "a JPEG taken the right way up is cleaned")
    }
    if !ImageKinds.writable.contains(.webP) {
        let made = run(tool, [dot("metadata-dot.webp")]).first
        check(made?.note == "Saved as PNG" && made?.file.map { kind($0) == .png && size(of: $0) == "1x1" } == true, "a see-through WebP, which this Mac cannot save, is cleaned into a PNG, and says so")
    }

    let bare = Fixture.photo("metadata-bare.jpg", width: 400, height: 300)
    let passed = run(tool, [bare], ["what": "place"]).first
    check(passed?.note == "Had no location in it" && passed?.file.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: bare)), "a photo with no location in it is passed on untouched, and says so")

    // A moving picture: three frames, a fifth of a second each, with a place written into it.
    let moving = movingPicture("metadata-moving.gif")
    if let file = run(tool, [moving]).first?.file, let source = CGImageSourceCreateWithURL(file as CFURL, nil) {
        let delay = entry(file, kCGImagePropertyGIFDictionary, kCGImagePropertyGIFDelayTime) as? Double
        print("     moving GIF: \(CGImageSourceGetCount(source)) frames, \(delay ?? 0) s each, left \(groups(file))")
        check(place(file) == nil && camera(file) == nil, "a moving GIF is cleaned")
        check(CGImageSourceGetCount(source) == 3 && delay == 0.2, "and still has its three frames and their timing")
    } else {
        check(false, "a moving GIF is cleaned")
    }

    check(run(tool, [Fixture.text("metadata-not.jpg", "hello")]).first?.failed == true, "a file that is not a picture fails")
    check(before != nil && (try? Data(contentsOf: photo)) == before, "the original is unchanged")
}

// MARK: Reading results back

/// The colours of a picture, for looking at single pixels. `upright` applies any turn stored in the
/// file; without it the pixels are read exactly as they are stored.
private struct Pixels {
    let width: Int, height: Int
    private(set) var bytes: [UInt8]

    init?(_ url: URL, upright: Bool = true) {
        let image: CGImage?
        if upright {
            image = try? Picture.load(url)
        } else {
            image = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        }
        guard let image else { return nil }
        width = image.width
        height = image.height
        bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }

    /// Red, green, blue and how solid it is, each from 0 to 255, at a point counted from the top left.
    subscript(x: Int, y: Int) -> [Int] {
        let start = (y * width + x) * 4
        return bytes[start..<start + 4].map { Int($0) }
    }

    /// The most any one colour of any one pixel differs from the same pixel of `other`.
    func furthest(from other: Pixels) -> Int {
        guard width == other.width, height == other.height else { return 255 }
        var most = 0
        for index in bytes.indices { most = max(most, abs(Int(bytes[index]) - Int(other.bytes[index]))) }
        return most
    }

    /// How far the colours are from those of `other`, on average.
    func drift(from other: Pixels) -> Double {
        guard width == other.width, height == other.height else { return 255 }
        var total = 0
        for index in bytes.indices { total += abs(Int(bytes[index]) - Int(other.bytes[index])) }
        return Double(total) / Double(bytes.count)
    }

    /// The average colour of a small patch centred `across` and `down` the picture, each from 0 to 1.
    func patch(_ across: Double, _ down: Double) -> [Int] {
        let reach = max(min(width, height) / 25, 1), x = Int(across * Double(width - 1)), y = Int(down * Double(height - 1))
        var sums = [0, 0, 0], count = 0
        for row in max(y - reach, 0)...min(y + reach, height - 1) {
            for column in max(x - reach, 0)...min(x + reach, width - 1) {
                for part in 0..<3 { sums[part] += self[column, row][part] }
                count += 1
            }
        }
        return sums.map { $0 / count }
    }
}

private extension Array where Element == Int {
    /// The most any one colour differs between two colours.
    func apart(from other: [Int]) -> Int {
        zip(self, other).map { abs($0 - $1) }.max() ?? 255
    }
}

/// What a picture file says about itself.
private func details(_ url: URL) -> [CFString: Any] {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return [:] }
    return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
}

private func entry(_ url: URL, _ group: CFString, _ key: CFString) -> Any? {
    (details(url)[group] as? [CFString: Any])?[key]
}

/// The groups of details in a file with what is in each, for printing.
private func groups(_ url: URL) -> String {
    var named: [String] = []
    for (key, value) in details(url) where (key as String).hasPrefix("{") {
        let within = (value as? [String: Any]).map { "[" + $0.keys.sorted().joined(separator: ",") + "]" } ?? ""
        named.append((key as String) + within)
    }
    return named.sorted().joined(separator: " ")
}

/// The names of the details in a file, such as "tiff:Make".
private func tags(_ url: URL) -> [String] {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let all = CGImageSourceCopyMetadataAtIndex(source, 0, nil) else { return [] }
    var names: [String] = []
    CGImageMetadataEnumerateTagsUsingBlock(all, nil, nil) { name, _ in
        names.append(name as String)
        return true
    }
    return names
}

private func kind(_ url: URL) -> UTType? {
    CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceGetType($0) }.flatMap { UTType($0 as String) }
}

/// The turn stored in the file: 1 when the pixels are the right way up as they stand.
private func turn(_ url: URL) -> Int {
    details(url)[kCGImagePropertyOrientation] as? Int ?? 1
}

/// How far north the file says it was taken.
private func place(_ url: URL) -> Double? {
    entry(url, kCGImagePropertyGPSDictionary, kCGImagePropertyGPSLatitude) as? Double
}

private func camera(_ url: URL) -> String? {
    entry(url, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFMake) as? String
}

private func taken(_ url: URL) -> String? {
    entry(url, kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeOriginal) as? String
}

private func size(of url: URL) -> String {
    Picture.size(url).map { "\($0.width)x\($0.height)" } ?? "none"
}

/// The name of a strong colour.
private func name(_ colour: [Int]) -> String {
    switch (colour[0] > 127, colour[1] > 127, colour[2] > 127) {
    case (true, false, false): return "red"
    case (false, true, false): return "green"
    case (false, false, true): return "blue"
    case (true, true, false): return "yellow"
    default: return "other"
    }
}

// MARK: Pictures made for these checks

private let colours = CGColorSpace(name: CGColorSpace.sRGB)!

private func drawn(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) -> CGImage {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: colours,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    draw(context)
    return context.makeImage()!
}

@discardableResult
private func saved(_ image: CGImage, _ name: String, kind: UTType = .png, _ properties: [CFString: Any] = [:]) -> URL {
    let url = Fixture.folder.appendingPathComponent(name)
    let target = CGImageDestinationCreateWithURL(url as CFURL, kind.identifier as CFString, 1, nil)!
    var how = properties
    how[kCGImageDestinationLossyCompressionQuality] = 0.95
    CGImageDestinationAddImage(target, image, how as CFDictionary)
    CGImageDestinationFinalize(target)
    return url
}

private func fill(_ context: CGContext, _ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ box: CGRect) {
    context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
    context.fill(box)
}

/// 300 by 200: red at the top left, green top right, blue bottom left, yellow bottom right.
private func corners(_ name: String) -> URL {
    saved(drawn(300, 200) { context in
        // A canvas counts up from the bottom.
        fill(context, 1, 0, 0, CGRect(x: 0, y: 100, width: 150, height: 100))
        fill(context, 0, 1, 0, CGRect(x: 150, y: 100, width: 150, height: 100))
        fill(context, 0, 0, 1, CGRect(x: 0, y: 0, width: 150, height: 100))
        fill(context, 1, 1, 0, CGRect(x: 150, y: 0, width: 150, height: 100))
    }, name)
}

/// 2000 by 1500 of black and white squares one pixel across.
private func stripes(_ name: String) -> URL {
    let width = 2000, height = 1500
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height { for x in 0..<width where (x + y) % 2 == 0 { for part in 0..<3 { bytes[(y * width + x) * 4 + part] = 0 } } }
    let context = CGContext(
        data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: colours,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    return saved(context.makeImage()!, name)
}

/// 400 by 300 in Display P3 with sixteen bits to a colour.
private func deep(_ name: String) -> URL {
    let wide = CGColorSpace(name: CGColorSpace.displayP3)!
    let context = CGContext(
        data: nil, width: 400, height: 300, bitsPerComponent: 16, bytesPerRow: 0, space: wide,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
    )!
    let ends = [CGColor(colorSpace: wide, components: [1, 0, 0, 1])!, CGColor(colorSpace: wide, components: [0, 1, 0, 1])!] as CFArray
    context.drawLinearGradient(CGGradient(colorsSpace: wide, colors: ends, locations: [0, 1])!, start: .zero, end: CGPoint(x: 400, y: 300), options: [])
    return saved(context.makeImage()!, name)
}

/// 1200 by 900: a shaded red ball, 500 across, on a plain pale wall, with a shadow under it.
private func subject(_ name: String, kind: UTType, turn: Int = 1) -> URL {
    saved(drawn(1200, 900) { context in
        fill(context, 0.93, 0.93, 0.9, CGRect(x: 0, y: 0, width: 1200, height: 900))
        context.setFillColor(CGColor(srgbRed: 0.75, green: 0.75, blue: 0.72, alpha: 1))
        context.fillEllipse(in: CGRect(x: 380, y: 130, width: 460, height: 70))
        let shades = [
            CGColor(srgbRed: 1, green: 0.55, blue: 0.4, alpha: 1), CGColor(srgbRed: 0.75, green: 0.1, blue: 0.1, alpha: 1),
            CGColor(srgbRed: 0.35, green: 0.02, blue: 0.05, alpha: 1),
        ] as CFArray
        context.addEllipse(in: CGRect(x: 350, y: 150, width: 500, height: 500))
        context.clip()
        context.drawRadialGradient(
            CGGradient(colorsSpace: colours, colors: shades, locations: [0, 0.6, 1])!, startCenter: CGPoint(x: 520, y: 500), startRadius: 0,
            endCenter: CGPoint(x: 600, y: 400), endRadius: 280, options: [.drawsAfterEndLocation]
        )
    }, name, kind: kind, [kCGImagePropertyOrientation: turn])
}

/// The smallest WebP there is: one see-through pixel. This Mac can open WebP but not save it, so the
/// file is spelled out byte by byte.
private func dot(_ name: String) -> URL {
    let url = Fixture.folder.appendingPathComponent(name)
    let bytes: [UInt8] = [
        0x52, 0x49, 0x46, 0x46, 0x1A, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x4C, 0x0D, 0x00, 0x00, 0x00,
        0x2F, 0x00, 0x00, 0x00, 0x10, 0x07, 0x10, 0x11, 0x11, 0x88, 0x88, 0xFE, 0x07, 0x00,
    ]
    try? Data(bytes).write(to: url)
    return url
}

/// 600 by 400 of one colour, with nothing in it to find.
private func flat(_ name: String) -> URL {
    saved(drawn(600, 400) { fill($0, 0.5, 0.6, 0.7, CGRect(x: 0, y: 0, width: 600, height: 400)) }, name)
}

/// A photo taken sideways, 800 by 600 as stored, with a great deal written into it.
private func loaded(_ name: String, kind: UTType) -> URL {
    saved(Fixture.drawing(width: 800, height: 600), name, kind: kind, [
        kCGImagePropertyOrientation: 6,
        kCGImagePropertyGPSDictionary: [
            kCGImagePropertyGPSLatitude: 51.5007, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 0.1246,
            kCGImagePropertyGPSLongitudeRef: "W", kCGImagePropertyGPSAltitude: 30.0,
        ] as [CFString: Any],
        kCGImagePropertyTIFFDictionary: [
            kCGImagePropertyTIFFMake: "Dotbelt", kCGImagePropertyTIFFModel: "Check Camera", kCGImagePropertyTIFFSoftware: "Check 1.0",
            kCGImagePropertyTIFFArtist: "A Person", kCGImagePropertyTIFFDateTime: "2026:01:02 03:04:05",
        ] as [CFString: Any],
        kCGImagePropertyExifDictionary: [
            kCGImagePropertyExifDateTimeOriginal: "2026:01:02 03:04:05", kCGImagePropertyExifLensModel: "Check 50mm",
            kCGImagePropertyExifBodySerialNumber: "SN12345", kCGImagePropertyExifUserComment: "a remark",
        ] as [CFString: Any],
        kCGImagePropertyIPTCDictionary: [
            kCGImagePropertyIPTCCity: "London", kCGImagePropertyIPTCCountryPrimaryLocationName: "United Kingdom",
            kCGImagePropertyIPTCKeywords: ["one", "two"], kCGImagePropertyIPTCByline: ["A Person"],
        ] as [CFString: Any],
        kCGImagePropertyMakerAppleDictionary: ["17": "ABCDEF-1234"] as [String: Any],
        kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGAuthor: "A Person", kCGImagePropertyPNGDescription: "a remark"] as [CFString: Any],
    ])
}

/// A moving GIF of three plain frames, a fifth of a second each, with a place and a camera written in.
private func movingPicture(_ name: String) -> URL {
    let url = Fixture.folder.appendingPathComponent(name)
    let target = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 3, nil)!
    CGImageDestinationSetProperties(target, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0] as [CFString: Any]] as CFDictionary)
    for frame in 0..<3 {
        let image = drawn(120, 80) { fill($0, CGFloat(frame) / 2, 0.4, 0.8, CGRect(x: 0, y: 0, width: 120, height: 80)) }
        CGImageDestinationAddImage(target, image, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2] as [CFString: Any],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 51.5007, kCGImagePropertyGPSLatitudeRef: "N"] as [CFString: Any],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Dotbelt"] as [CFString: Any],
        ] as CFDictionary)
    }
    CGImageDestinationFinalize(target)
    return url
}

// MARK: Crop, Watermark, Make Icons, Blur Faces

import AppKit
import CoreText
import SwiftUI

private func checkCrop() {
    section("Crop Images")
    let tool = CropImages()
    let photo = Fixture.photo("crop-a.jpg", gps: true)
    let before = try? Data(contentsOf: photo)

    let shapes: [String] = { if case .pick(let all) = tool.options[0].kind { return all.map(\.0) } else { return [] } }()
    check(shapes == ["square", "4:3", "3:2", "16:9", "9:16", "4:5", "trim"], "Crop Images offers Square, 4:3, 3:2, 16:9, 9:16, 4:5 and Trim edges")
    let shown = { (shape: String) in tool.options[1].when?(Settings(["shape": shape])) ?? true }
    check(shown("square") && shown("16:9") && !shown("trim"), "what to keep in the frame is asked for a shape and not for trimming")

    // A 1600 by 1200 photo cut to each shape.
    for (shape, wanted) in [("square", "1200x1200"), ("3:2", "1600x1067"), ("16:9", "1600x900"), ("9:16", "675x1200"), ("4:5", "960x1200"), ("21:9", "1600x686")] {
        let made = run(tool, [photo], ["shape": shape]).first
        check(made?.file.map { size(of: $0) } == wanted && made?.note == wanted.replacingOccurrences(of: "x", with: " × "), "a 1600 by 1200 photo cut to \(shape) is \(wanted), and the note says so")
    }
    let same = run(tool, [photo], ["shape": "4:3"]).first
    print("     its note: \(same?.note ?? "")")
    check(same?.note == "Already 4:3" && same?.file.flatMap { try? Data(contentsOf: $0) } == before, "a photo that is 4:3 already is passed on untouched, with a note")
    let nearly = CropImages.fit((16, 9), in: (1366, 768))
    check(nearly.width == 1366 && nearly.height == 768 && CropImages.fit((16, 9), in: (1400, 768)).width == 1365, "a size as near 16:9 as whole pixels allow counts as 16:9 already")

    // Taken with the camera on its side: shown 1200 wide and 1600 tall.
    let sideways = Fixture.photo("crop-turned.jpg", gps: true, turn: 6)
    let wide = run(tool, [sideways], ["shape": "16:9"]).first?.file, tall = run(tool, [sideways], ["shape": "9:16"]).first?.file
    check(wide.map { size(of: $0) } == "1200x675" && tall.map { size(of: $0) } == "900x1600", "16:9 is wide and 9:16 is tall whichever way the photo was held")
    if let wide, let was = Pixels(sideways), let now = Pixels(wide, upright: false) {
        check(kind(wide) == .jpeg && wide.pathExtension == "jpg" && turn(wide) == 1 && place(wide) == 51.5007 && camera(wide) == "Dotbelt", "it stays a JPEG, upright, with its place and camera")
        // The middle of the photo as shown: 462 rows down.
        let apart = [(0.2, 0.2), (0.8, 0.2), (0.2, 0.8), (0.8, 0.8)].map { spot in
            now.patch(spot.0, spot.1).apart(from: was.patch(spot.0, (462.5 + spot.1 * 675) / 1600))
        }
        print("     colour at four spots against the same spots of the original, furthest apart: \(apart.max() ?? 255) of 255")
        check((apart.max() ?? 255) <= 6, "and shows the middle of the photo")
    } else {
        check(false, "a photo taken sideways can be cropped")
    }

    // Every pixel kept must be exactly the pixel that was there.
    let detailed = Fixture.photo("crop-detailed.png", width: 800, height: 600, kind: .png)
    /// How many pixels of a cut differ from the original, when the cut starts `left` across and `top` down.
    func wrong(_ file: URL?, left: Int, top: Int) -> Int? {
        guard let file, let was = Pixels(detailed), let now = Pixels(file) else { return nil }
        var count = 0
        for y in 0..<now.height { for x in 0..<now.width where now[x, y] != was[x + left, y + top] { count += 1 } }
        return count
    }
    let square = run(tool, [detailed]).first?.file
    check(square.map { kind($0) == .png && size(of: $0) == "600x600" } == true && wrong(square, left: 100, top: 0) == 0, "a square cut from the middle of a PNG is the middle 600 pixels, not one of them changed")

    // The subject, with a finder that says where it is.
    let right = run(CropImages(finder: { _ in CGPoint(x: 700, y: 300) }), [detailed], ["around": "subject"]).first?.file
    check(wrong(right, left: 200, top: 0) == 0, "with the subject near the right edge the cut goes as far right as the picture allows")
    let offset = run(CropImages(finder: { _ in CGPoint(x: 350, y: 300) }), [detailed], ["around": "subject"]).first?.file
    check(wrong(offset, left: 50, top: 0) == 0, "with the subject left of the middle the cut is centred on it")
    let strip = run(CropImages(finder: { _ in CGPoint(x: 400, y: 20) }), [detailed], ["around": "subject", "shape": "16:9"]).first?.file
    check(strip.map { size(of: $0) } == "800x450" && wrong(strip, left: 0, top: 0) == 0, "a wide cut with the subject at the top keeps the top")
    let lost = run(CropImages(finder: { _ in nil }), [detailed], ["around": "subject"]).first
    print("     with nothing to find: \(lost?.note ?? "")")
    check(wrong(lost?.file, left: 100, top: 0) == 0 && lost?.note.contains("nothing stood out") == true, "when nothing stands out the middle is kept, and the note says so")

    // The real finder: a red ball 300 across, well to one side of a plain wall.
    for (side, width, height, x, y) in [("right", 1600, 900, 1300, 450), ("left", 1600, 900, 300, 450), ("top", 900, 1600, 450, 300), ("bottom", 900, 1600, 450, 1300)] {
        let picture = ball("crop-ball-\(side).png", width: width, height: height, at: x, y)
        guard let found = run(tool, [picture], ["around": "subject"]).first?.file.flatMap({ Pixels($0) }),
              let middle = run(tool, [picture]).first?.file.flatMap({ Pixels($0) })
        else { check(false, "a ball at the \(side) is found"); continue }
        let whole = red(in: found), cut = red(in: middle)
        print("     ball at the \(side): around the subject it is \(whole.width) by \(whole.height) at \(whole.left), \(whole.top) of 900; from the middle \(cut.width) by \(cut.height)")
        let inFrame = abs(whole.width - 300) <= 3 && abs(whole.height - 300) <= 3 && whole.left > 0 && whole.top > 0 && whole.right < 899 && whole.bottom < 899
        check(found.width == 900 && found.height == 900 && inFrame && min(cut.width, cut.height) < 150, "Vision finds a ball at the \(side): the whole of it is in the square, where a cut from the middle loses most of it")
    }
    // A pale ball that hardly shows against the wall, 300 across with its middle 300 from the left of 1600.
    let pale = saved(drawn(1600, 900) { context in
        fill(context, 0.93, 0.93, 0.9, CGRect(x: 0, y: 0, width: 1600, height: 900))
        context.setFillColor(CGColor(srgbRed: 0.8, green: 0.82, blue: 0.8, alpha: 1))
        context.fillEllipse(in: CGRect(x: 150, y: 300, width: 300, height: 300))
    }, "crop-pale.png")
    let faint = run(tool, [pale], ["around": "subject"]).first?.file.flatMap { Pixels($0) }.map { found(in: $0) { red, _, _ in red < 220 } }
    let missed = run(tool, [pale]).first?.file.flatMap { Pixels($0) }.map { found(in: $0) { red, _, _ in red < 220 } }
    print("     a pale ball at the left: around the subject it is \(faint?.width ?? 0) by \(faint?.height ?? 0) at \(faint?.left ?? 0), \(faint?.top ?? 0); from the middle \(missed?.width ?? 0) by \(missed?.height ?? 0)")
    check(faint.map { abs($0.width - 300) <= 3 && abs($0.height - 300) <= 3 } == true && missed.map { $0.width < 150 } == true, "a subject that hardly stands out is still kept whole when it is away from the middle")
    let plain = sloped("crop-slope.png")
    let unmoved = run(tool, [plain], ["around": "subject"]).first, central = run(tool, [plain]).first
    check(unmoved?.note.contains("nothing stood out") == true && unmoved?.file.flatMap { Pixels($0)?.bytes } == central?.file.flatMap { Pixels($0)?.bytes },
          "in a picture of nothing but a slope of colour Vision finds no subject, and the middle is kept")

    // Trimming.
    let sheet = framed("crop-framed.png")
    let trimmed = run(tool, [sheet], ["shape": "trim"]).first
    if let file = trimmed?.file, let inner = Pixels(Fixture.photo("crop-inner.png", width: 400, height: 300, kind: .png)), let now = Pixels(file) {
        check(size(of: file) == "400x300" && trimmed?.note == "400 × 300" && kind(file) == .png, "Trim edges takes a white border off a PNG, leaving the 400 by 300 picture inside")
        check(now.furthest(from: inner) == 0, "and the picture left is exact: the border was uneven, 70 left, 50 right, 30 above and 50 below")
    } else {
        check(false, "Trim edges takes a white border off a PNG")
    }
    for quality in [0.95, 0.8, 0.5] {
        let made = run(tool, [framed("crop-framed-\(Int(quality * 100)).jpg", kind: .jpeg, quality: quality)], ["shape": "trim"]).first?.file
        let left = made.flatMap { Picture.size($0) }
        print("     a JPEG of quality \(Int(quality * 100)) trims to \(left?.width ?? 0) by \(left?.height ?? 0)")
        check(left.map { $0.width >= 400 && $0.width <= 404 && $0.height >= 300 && $0.height <= 304 } == true && made.map { kind($0) == .jpeg } == true,
              "a white border is taken off a JPEG of quality \(Int(quality * 100)) to within two pixels a side, for all the ripples saving leaves in it")
    }
    let bars = run(tool, [barred("crop-bars.png")], ["shape": "trim"]).first?.file
    check(bars.map { size(of: $0) } == "400x220", "black bars above and below are taken off, and the sides with no border are left")
    let clear = run(tool, [padded("crop-padded.png")], ["shape": "trim"]).first?.file
    check(clear.map { size(of: $0) == "200x150" && kind($0) == .png } == true && clear.flatMap { Pixels($0) }.map { $0[0, 0][3] == 255 && $0[199, 149][3] == 255 } == true,
          "see-through padding round a PNG is trimmed away")
    let bare = run(tool, [detailed], ["shape": "trim"]).first
    check(bare?.note == "No plain edges to trim" && bare?.file.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: detailed)), "a picture with no border is passed on untouched, and says so")
    let blank = flat("crop-blank.png")
    let nothing = run(tool, [blank], ["shape": "trim"]).first
    print("     a picture of one colour: \(nothing?.note ?? "")")
    check(nothing?.failed == false && nothing?.note.contains("plain colour") == true && nothing?.file.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: blank)), "a picture of one colour is passed on untouched, not trimmed to nothing")

    // Kinds and depth.
    for (name, type) in [("crop-b.heic", UTType.heic), ("crop-b.tiff", .tiff)] {
        let made = run(tool, [Fixture.photo(name, width: 800, height: 600, kind: type)]).first?.file
        check(made.map { kind($0) == type && size(of: $0) == "600x600" } == true, "\(type.preferredFilenameExtension?.uppercased() ?? "") stays \(type.preferredFilenameExtension?.uppercased() ?? "")")
    }
    if let file = run(tool, [deep("crop-deep.png")]).first?.file {
        let depth = details(file)[kCGImagePropertyDepth] as? Int, colour = details(file)[kCGImagePropertyProfileName] as? String
        check(size(of: file) == "300x300" && depth == 16 && colour?.contains("P3") == true, "a picture with deep, wide colour keeps it")
    } else {
        check(false, "a picture with deep, wide colour can be cropped")
    }
    let round = run(tool, [Fixture.photo("crop-clear.png", width: 800, height: 600, kind: .png, alpha: true)]).first?.file.flatMap { Pixels($0) }
    check(round.map { $0[300, 2][3] == 255 && $0[2, 2][3] == 0 } == true, "a see-through PNG stays see-through where it was")

    let odd = run(tool, [photo], ["shape": "round"]).first
    check(odd?.failed == true && odd?.note.contains("Choose a shape") == true, "a shape that is not one is refused in plain words")
    check(run(tool, [Fixture.text("crop-not.png", "hello")]).first?.failed == true && run(tool, [Fixture.text("crop-not-2.png", "hello")], ["shape": "trim"]).first?.failed == true, "a file that is not a picture fails")
    check(sameAtOnce(tool, several("crop-many"), ["shape": "4:5", "around": "subject"]), "a dozen pictures cropped around their subjects at once come out the same as each done alone")
    check(sameAtOnce(tool, several("crop-many-trim", border: true), ["shape": "trim"]), "and a dozen trimmed at once do too")
    check(before != nil && (try? Data(contentsOf: photo)) == before, "the original is unchanged")
}

private func checkWatermark() {
    section("Watermark")
    let tool = WatermarkImages()
    let photo = Fixture.photo("mark-a.png", width: 1200, height: 800, kind: .png)
    let before = try? Data(contentsOf: photo)
    /// What a watermark changed in a picture: nil when it failed.
    func marks(_ input: URL, _ changes: [String: String], over least: Int = 0) -> Change? {
        guard let file = run(tool, [input], changes).first?.file, let was = Pixels(input), let now = Pixels(file) else { return nil }
        return change(from: was, to: now, over: least)
    }

    let corner = marks(photo, ["text": "Dotbelt"])
    if let corner {
        print("     in the corner: \(corner.count) pixels changed, in a box \(corner.width) by \(corner.height) from \(corner.left), \(corner.top) to \(corner.right), \(corner.bottom) of 1200 by 800")
        check(corner.count > 3000 && corner.left > 700 && corner.top > 600, "Watermark changes pixels in the bottom right corner and nowhere else in a PNG")
        check(abs(corner.width - 360) <= 3, "at 30% the words, edge and all, are 30% of the picture's width")
        check(abs(1200 - 24 - 1 - corner.right) <= 2 && abs(800 - 24 - 1 - corner.bottom) <= 2, "and sit 24 pixels in from the corner: 3% of the shorter side")
    } else {
        check(false, "Watermark lays words over a PNG")
    }
    let middle = marks(photo, ["text": "Dotbelt", "where": "middle", "size": "60"])
    if let middle {
        print("     in the middle at 60%: a box \(middle.width) by \(middle.height) from \(middle.left), \(middle.top)")
        check(abs(middle.left + middle.right - 1199) <= 4 && abs(middle.top + middle.bottom - 799) <= 4, "in the middle the words are centred, and the rest is untouched")
        check(abs(middle.width - 720) <= 3 && middle.height < 400, "at 60% they are twice as wide")
    } else {
        check(false, "Watermark lays words across the middle")
    }
    if let file = run(tool, [photo], ["text": "Dotbelt", "where": "tiled", "size": "20"]).first?.file, let was = Pixels(photo), let now = Pixels(file) {
        // The picture as a grid of three by three: every part must have some of the words in it.
        var least = Int.max
        for row in 0..<3 {
            for column in 0..<3 {
                least = min(least, change(from: was, to: now) { x, y in x / 400 == column && y * 3 / 800 == row }.count)
            }
        }
        let all = change(from: was, to: now)
        print("     tiled: \(all.count * 100 / (1200 * 800))% of the picture changed, at least \(least) pixels in each ninth")
        check(least > 1000 && all.count < 1200 * 800 / 2 && all.left < 30 && all.top < 30 && all.right > 1170 && all.bottom > 770, "tiled, the words are repeated over the whole picture with the picture showing between them")
    } else {
        check(false, "Watermark tiles words over a picture")
    }

    // How solid it is. On black every changed pixel is the mark alone.
    let black = shade("mark-black.png", 0), white = shade("mark-white.png", 1)
    func brightest(_ changes: [String: String]) -> Int? {
        run(tool, [black], changes).first?.file.flatMap { Pixels($0) }.map { reds($0).most }
    }
    let solid = brightest(["text": "Dotbelt", "where": "middle", "strength": "100"]), usual = brightest(["text": "Dotbelt", "where": "middle"])
    let faint = brightest(["text": "Dotbelt", "where": "middle", "strength": "20"])
    print("     white letters on black: \(solid ?? 0) of 255 at 100%, \(usual ?? 0) at 50%, \(faint ?? 0) at 20%")
    check(solid == 255 && usual.map { abs($0 - 128) <= 3 } == true && faint.map { abs($0 - 51) <= 3 } == true, "the strength is how solid the letters are: pure white at 100%, half at 50%, a fifth at 20%")
    if let file = run(tool, [white], ["text": "Dotbelt", "where": "middle", "strength": "100"]).first?.file, let now = Pixels(file) {
        let darkest = reds(now).least, dark = (0..<now.width * now.height).filter { now.bytes[$0 * 4] < 128 }.count
        let box = Pixels(white).map { change(from: $0, to: now) } ?? Change()
        print("     on white: the edge is as dark as \(darkest) of 255, over \(dark) pixels of a box \(box.width) by \(box.height)")
        check(darkest < 100 && dark > 300, "on a white picture the letters still show, by their dark edge")
        check(dark < box.width * box.height / 4 && now[5, 5] == [255, 255, 255, 255], "which is thin: most of the room the words take is still white")
    } else {
        check(false, "Watermark shows on a white picture")
    }

    let long = marks(photo, ["text": "A very long line of words that would never fit across a picture at this size", "size": "100"])
    print("     a long line at the full width: from \(long?.left ?? 0) to \(long?.right ?? 0) of 1200")
    check(long.map { $0.left >= 22 && $0.right <= 1177 && $0.width > 1100 } == true, "words asked for at the full width stop short of the picture's sides")
    let big = marks(photo, ["text": "I", "where": "middle", "size": "100"])
    print("     one letter at the full width: \(big?.width ?? 0) by \(big?.height ?? 0)")
    check(big.map { $0.top >= 22 && $0.bottom <= 777 && $0.height > 700 } == true, "and one letter asked for at the full width is made no taller than the picture")

    // The file stays what it was.
    let sideways = Fixture.photo("mark-turned.jpg", gps: true, turn: 6)
    if let file = run(tool, [sideways], ["text": "Dotbelt", "strength": "100"]).first?.file, let was = Pixels(sideways), let now = Pixels(file, upright: false) {
        let strong = change(from: was, to: now, over: 90)
        print("     on a JPEG taken sideways: strong changes in a box from \(strong.left), \(strong.top) to \(strong.right), \(strong.bottom) of 1200 by 1600")
        check(kind(file) == .jpeg && now.width == 1200 && now.height == 1600 && turn(file) == 1 && place(file) == 51.5007 && camera(file) == "Dotbelt", "a photo taken sideways stays a JPEG, comes out upright and keeps its place and camera")
        check(strong.count > 2000 && strong.left > 700 && strong.top > 1400, "and is marked in the bottom right corner as it is shown")
    } else {
        check(false, "a photo taken sideways can be watermarked")
    }
    if let file = run(tool, [deep("mark-deep.png")], ["text": "Dotbelt"]).first?.file {
        let depth = details(file)[kCGImagePropertyDepth] as? Int, colour = details(file)[kCGImagePropertyProfileName] as? String
        check(size(of: file) == "400x300" && depth == 16 && colour?.contains("P3") == true, "a picture with deep, wide colour keeps it")
    } else {
        check(false, "a picture with deep, wide colour can be watermarked")
    }
    let grey = run(tool, [greyed("mark-grey.png")], ["text": "Dotbelt", "strength": "100"]).first?.file
    check(grey.map { details($0)[kCGImagePropertyColorModel] as? String == "Gray" } == true && grey.flatMap { Pixels($0) }.map { reds($0).most == 255 } == true, "a black and white picture stays black and white, with white letters on it")
    let clear = run(tool, [Fixture.photo("mark-clear.png", width: 800, height: 600, kind: .png, alpha: true)], ["text": "Dotbelt", "where": "middle"]).first?.file
    check(clear.map { kind($0) == .png } == true && clear.flatMap { Pixels($0) }.map { $0[2, 2][3] == 0 && $0[400, 100][3] == 255 } == true, "a see-through PNG stays see-through")
    for (name, type) in [("mark-b.heic", UTType.heic), ("mark-b.tiff", .tiff)] {
        let made = run(tool, [Fixture.photo(name, width: 800, height: 600, kind: type)], ["text": "Dotbelt"]).first?.file
        check(made.map { kind($0) == type && size(of: $0) == "800x600" } == true, "\(type.preferredFilenameExtension?.uppercased() ?? "") stays \(type.preferredFilenameExtension?.uppercased() ?? "")")
    }

    let empty = run(tool, [photo]).first, blank = run(tool, [photo], ["text": "   "]).first
    print("     with no words: \(empty?.note ?? "")")
    check(empty?.failed == true && empty?.file == nil && empty?.note == "Type the words for the watermark first." && blank?.failed == true, "no words, or nothing but spaces, is a plain failure")
    check(run(tool, [Fixture.text("mark-not.png", "hello")], ["text": "Dotbelt"]).first?.failed == true, "a file that is not a picture fails")
    check(sameAtOnce(tool, several("mark-many"), ["text": "Dotbelt", "where": "tiled"]), "a dozen pictures watermarked at once come out the same as each done alone")
    check(before != nil && (try? Data(contentsOf: photo)) == before, "the original is unchanged")
}

private func checkMakeIcons() {
    section("Make Icons")
    let tool = MakeIcons()
    // Red at the top left, green top right, blue bottom left, yellow bottom right.
    let art = quartered("icon-art.png", width: 1024, height: 1024)
    let before = try? Data(contentsOf: art)
    let files = FileManager.default
    func names(in folder: URL) -> [String] { ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
    /// The colours at the four corners of an icon, a fifth of the way in.
    func look(_ pixels: Pixels) -> String {
        let near = pixels.width / 5, far = pixels.width - 1 - near
        return [pixels[near, near], pixels[far, near], pixels[near, far], pixels[far, far]].map(name).joined(separator: " ")
    }
    let shown = { (target: String) in tool.options[1].when?(Settings(["for": target])) ?? true }
    check(shown("mac") && !shown("web") && !shown("iphone"), "the rounded square is offered for a Mac and not for a site or an iPhone")

    // A Mac icon, with the picture's own shape.
    let plain = run(tool, [art], ["round": "no"]).first
    if let folder = plain?.file {
        check(folder.lastPathComponent == "icon-art" && names(in: folder) == ["icon-art.icns", "icon-art.iconset"] && plain?.note == "", "for a Mac, Make Icons fills a folder named after the picture with an icns file and an iconset")
        let set = folder.appendingPathComponent("icon-art.iconset")
        let wanted = [
            ("icon_16x16.png", 16, 72), ("icon_16x16@2x.png", 32, 144), ("icon_32x32.png", 32, 72), ("icon_32x32@2x.png", 64, 144),
            ("icon_128x128.png", 128, 72), ("icon_128x128@2x.png", 256, 144), ("icon_256x256.png", 256, 72), ("icon_256x256@2x.png", 512, 144),
            ("icon_512x512.png", 512, 72), ("icon_512x512@2x.png", 1024, 144),
        ]
        check(names(in: set) == wanted.map(\.0).sorted(), "the iconset holds the ten pictures an icon is built from, named as Apple names them")
        let right = wanted.allSatisfy { name, side, dots in
            let file = set.appendingPathComponent(name)
            return kind(file) == .png && size(of: file) == "\(side)x\(side)" && details(file)[kCGImagePropertyDPIWidth] as? Double == Double(dots)
                && Pixels(file).map(look) == "red green blue yellow"
        }
        check(right, "each is a PNG of the right size, the larger of each pair marked as two pixels to the point, with the picture the right way round")

        let icns = folder.appendingPathComponent("icon-art.icns")
        let inside = pictures(in: icns)
        print("     inside the icns: \(inside.map { "\($0.side)@\($0.dots)" }.joined(separator: " "))")
        print("     its parts: \(parts(of: icns).joined(separator: " "))")
        check(kind(icns)?.identifier == "com.apple.icns" && inside.map(\.side).sorted() == [16, 32, 32, 64, 128, 256, 256, 512, 512, 1024], "the icns file reads back with all ten sizes inside")
        check(inside.filter { $0.dots == 144 }.map(\.side).sorted() == [32, 64, 256, 512, 1024] && inside.allSatisfy { $0.look == "red green blue yellow" }, "five of them are the sharper ones, and every one shows the picture")
        let whole = NSImage(contentsOf: icns)
        print("     opened as a picture: \(Int(whole?.size.width ?? 0)) points across, with \(whole?.representations.map { "\($0.pixelsWide)" }.joined(separator: " ") ?? "nothing") pixels")
        check(whole?.isValid == true && whole?.representations.count == 10 && whole?.representations.map(\.pixelsWide).max() == 1024, "and the Mac opens it as one picture with all ten inside")
    } else {
        print("     \(plain?.note ?? "no result")")
        check(false, "Make Icons makes a Mac icon")
    }

    // Drawn into the rounded square.
    if let folder = run(tool, [art]).first?.file, let large = Pixels(folder.appendingPathComponent("icon-art.iconset/icon_512x512@2x.png")) {
        check(look(large) == "red green blue yellow" && large[512, 512][3] == 255, "with the rounded square on, the picture is still there")
        check(large[5, 5][3] == 0 && large[512, 95][3] == 0 && large[95, 512][3] == 0 && large[928, 512][3] == 0 && large[512, 928][3] == 0, "with a clear margin all round")
        check(large[512, 104][3] == 255 && large[104, 512][3] == 255 && large[919, 512][3] == 255 && large[512, 919][3] == 255, "it fills 824 of the 1024 pixels")
        check(large[112, 112][3] == 0 && large[911, 911][3] == 0 && large[170, 170][3] == 255, "and its corners are rounded off")

        // Against the rounded square the system itself draws.
        let theirs = shape(SwiftUI.Path(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerRadius: 185.4, style: .continuous).cgPath)
        let circular = shape(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185.4, cornerHeight: 185.4, transform: nil))
        var differ = 0, most = 0, ordinary = 0
        for index in theirs.indices {
            let solid = Int(large.bytes[index * 4 + 3]), gap = abs(solid - Int(theirs[index]))
            if gap > 2 { differ += 1 }
            most = max(most, gap)
            if abs(solid - Int(circular[index])) > 2 { ordinary += 1 }
        }
        print("     against the system's own continuous rounded square: \(differ) pixels differ, the most by \(most) of 255; against a plain rounded one \(ordinary) differ")
        check(differ == 0 && ordinary > 1000, "the shape is Apple's rounded square with continuous corners, to the pixel")
        let small = Pixels(folder.appendingPathComponent("icon-art.iconset/icon_16x16.png"))
        check(small.map { $0[0, 0][3] == 0 && $0[8, 8][3] == 255 && look($0) == "red green blue yellow" } == true, "the smallest size has the same shape")
        check(pictures(in: folder.appendingPathComponent("icon-art.icns")).first { $0.side == 1024 }?.clear == true, "and the icns holds the rounded picture")
    } else {
        check(false, "Make Icons draws a Mac icon into the rounded square")
    }

    // A site.
    let round = Fixture.photo("icon-round.png", width: 600, height: 600, kind: .png, alpha: true)
    if let folder = run(tool, [round], ["for": "web"]).first?.file {
        check(names(in: folder) == ["apple-touch-icon.png", "favicon.ico", "icon-192.png", "icon-512.png"], "for a site it makes a favicon, an Apple touch icon and icons of 192 and 512")
        let favicon = folder.appendingPathComponent("favicon.ico")
        let inside = pictures(in: favicon)
        print("     inside the favicon: \(inside.map { "\($0.side)" }.joined(separator: " ")), listed in its header as \(listed(in: favicon))")
        check(kind(favicon)?.identifier == "com.microsoft.ico" && inside.map(\.side).sorted() == [16, 32, 48] && listed(in: favicon).sorted() == [16, 32, 48], "the favicon reads back with 16, 32 and 48 inside")
        check(inside.allSatisfy { $0.clear }, "each see-through where the picture was")
        let sizes = ["apple-touch-icon.png": "180x180", "icon-192.png": "192x192", "icon-512.png": "512x512"]
        check(sizes.allSatisfy { size(of: folder.appendingPathComponent($0.key)) == $0.value && kind(folder.appendingPathComponent($0.key)) == .png }, "the others are PNGs of 180, 192 and 512")
        let touch = Pixels(folder.appendingPathComponent("apple-touch-icon.png")), large = Pixels(folder.appendingPathComponent("icon-512.png"))
        check(touch.map { $0[1, 1] == [255, 255, 255, 255] && $0[90, 90][3] == 255 } == true && colours(of: folder.appendingPathComponent("apple-touch-icon.png")) == 2, "the Apple touch icon is laid on white, as a phone would otherwise paint it on black")
        check(large.map { $0[1, 1][3] == 0 && $0[256, 256][3] == 255 } == true, "and the rest stay see-through")
    } else {
        check(false, "Make Icons makes the icons for a site")
    }

    // An iPhone.
    let phone = run(tool, [round], ["for": "iphone"]).first
    if let folder = phone?.file {
        let file = folder.appendingPathComponent("icon-round-1024.png")
        check(names(in: folder) == ["icon-round-1024.png"] && size(of: file) == "1024x1024" && kind(file) == .png, "for an iPhone it makes one PNG of 1024")
        print("     PNG colour kind \(colours(of: file) ?? -1) (2 is colour with nothing see-through, 6 has a see-through part); corner \(Pixels(file)?[2, 2] ?? [])")
        check(colours(of: file) == 2 && details(file)[kCGImagePropertyHasAlpha] as? Bool != true && Pixels(file)?[2, 2] == [255, 255, 255, 255], "with nothing see-through in it: the clear corners of the picture are white")
        check(phone?.note == "Smaller than 1024 pixels, so it was enlarged", "a picture smaller than 1024 still works, and the note says it was enlarged")
    } else {
        check(false, "Make Icons makes an iPhone icon")
    }

    // Not square: 300 by 200 with a white strip 50 wide down each side of the coloured middle.
    let oblong = quartered("icon-oblong.png", width: 300, height: 200, strip: 50)
    let cut = run(tool, [oblong], ["round": "no"]).first
    print("     a 300 by 200 picture: \(cut?.note ?? "")")
    let middle = cut?.file.flatMap { Pixels($0.appendingPathComponent("icon-oblong.iconset/icon_128x128.png")) }
    check(middle.map { look($0) == "red green blue yellow" && name($0[2, 32]) == "red" && name($0[125, 32]) == "green" } == true, "a picture that is not square is cut to its middle square: the strips at its sides are gone")
    check(cut?.note == "Cut to its middle square · Smaller than 1024 pixels, so it was enlarged", "and the note says both that and that it was enlarged")
    let wide = run(tool, [Fixture.photo("icon-wide.jpg")], ["for": "web"]).first
    check(wide?.note == "Cut to its middle square" && wide?.file.map { size(of: $0.appendingPathComponent("icon-512.png")) } == "512x512", "a large photo that is not square says only that it was cut")

    // Fine detail must blend, not speckle, on the way down to 16 pixels.
    if let folder = run(tool, [stripes("icon-stripes.png")], ["round": "no"]).first?.file, let tiny = Pixels(folder.appendingPathComponent("icon-stripes.iconset/icon_16x16.png")) {
        let greys = (0..<256).map { Int(tiny.bytes[$0 * 4]) }
        print("     lines one pixel wide at 16 pixels: every pixel between \(greys.min() ?? 0) and \(greys.max() ?? 0) of 255")
        check((greys.min() ?? 0) > 110 && (greys.max() ?? 255) < 146, "fine lines blend to an even grey in the smallest icon")
    } else {
        check(false, "fine lines can be made into an icon")
    }
    let depth = run(tool, [deep("icon-deep.png")], ["for": "iphone"]).first?.file.map { details($0.appendingPathComponent("icon-deep-1024.png")) }
    check(depth?[kCGImagePropertyDepth] as? Int == 8 && (depth?[kCGImagePropertyProfileName] as? String)?.contains("sRGB") == true, "icons are saved in everyday colour, whatever the picture came in")

    // Stopped part of the way through, it leaves nothing half made.
    let halfway = scratch.appendingPathComponent("out/make-icons-stopped", isDirectory: true)
    try? files.createDirectory(at: halfway, withIntermediateDirectories: true)
    var steps = 0, stopped = false
    do {
        _ = try tool.run(Job(inputs: [art], settings: Settings(for: tool.options), folder: halfway, report: { _, _ in steps += 1 }, stopped: { steps >= 6 }))
    } catch is Stopped {
        stopped = true
    } catch {}
    check(stopped && names(in: halfway).isEmpty, "stopped part of the way through, it leaves no folder half filled")

    let broken = run(tool, [Fixture.text("icon-not.png", "hello"), art])
    check(broken.count == 2 && broken[0].failed && broken[0].file == nil && !broken[1].failed, "a file that is not a picture fails by itself")
    check(sameAtOnce(tool, several("icon-many")), "a dozen pictures made into icons at once come out the same as each done alone")
    check(before != nil && (try? Data(contentsOf: art)) == before, "the original is unchanged")
}

private func checkBlurFaces() {
    section("Blur Faces")
    let photo = Fixture.photo("faces-a.png", width: 800, height: 600, kind: .png)
    let before = try? Data(contentsOf: photo)
    // Two faces, where the checks say they are.
    let faces = [CGRect(x: 200, y: 150, width: 100, height: 120), CGRect(x: 520, y: 300, width: 150, height: 150)]
    let areas = faces.map { $0.insetBy(dx: -$0.width * 0.2, dy: -$0.height * 0.2) }
    let tool = BlurFaces(finder: { _ in faces })
    let shown = { (style: String) in tool.options[1].when?(Settings(["style": style])) ?? true }
    check(shown("blur") && shown("pixels") && !shown("block"), "the amount is asked for a blur and for squares, and not for a block")

    /// The picture after hiding, with what changed outside the areas round the faces and the look of each face.
    func hidden(_ changes: [String: String]) -> (now: Pixels, outside: Int, note: String)? {
        guard let made = run(tool, [photo], changes).first, let file = made.file, let was = Pixels(photo), let now = Pixels(file) else { return nil }
        let outside = change(from: was, to: now) { x, y in !areas.contains { $0.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) } }.count
        return (now, outside, made.note)
    }
    guard let was = Pixels(photo) else { check(false, "the picture to hide faces in can be read"); return }
    print("     as drawn, a face: \(shades(was, faces[0])) colours, neighbours up to \(roughness(was, faces[0])) of 255 apart")

    if let block = hidden(["style": "block"]) {
        check(block.note == "2 faces", "Blur Faces says how many faces it hid")
        check(faces.allSatisfy { shades(block.now, $0) == 1 } && areas.allSatisfy { shades(block.now, $0.insetBy(dx: 1, dy: 1)) == 1 } && block.now[250, 210] == [0, 0, 0, 255], "a block covers each face, and a fifth more on every side, in solid black")
        check(block.outside == 0, "and not a pixel is changed outside those areas")
    } else {
        check(false, "Blur Faces covers faces with a block")
    }
    if let squares = hidden(["style": "pixels"]), let fine = hidden(["style": "pixels", "amount": "10"]), let coarse = hidden(["style": "pixels", "amount": "100"]) {
        let counts = [fine, squares, coarse].map { shades($0.now, areas[0]) }
        print("     as squares, colours left in the first area at 10%, 50% and 100%: \(counts)")
        check(squares.outside == 0 && fine.outside == 0 && coarse.outside == 0 && squares.now.furthest(from: was) > 60, "squares change the faces and nothing outside their areas")
        check(counts[0] <= 12 * 15 && counts[0] > counts[1] && counts[1] > counts[2] && counts[2] <= 12, "a higher amount leaves fewer, larger squares: from a dozen across down to three")
        let gap = average(squares.now, faces[1]).apart(from: average(was, faces[1]))
        print("     the average colour of a face in squares is \(gap) of 255 from what it was")
        check(gap <= 12, "and the squares are the colours that were there, averaged")
    } else {
        check(false, "Blur Faces breaks faces into squares")
    }
    if let blur = hidden([:]), let light = hidden(["amount": "10"]), let heavy = hidden(["amount": "100"]) {
        let rough = [light, blur, heavy].map { roughness($0.now, faces[0]) }
        print("     blurred, neighbours inside a face at 10%, 50% and 100%: up to \(rough) of 255 apart")
        check(blur.note == "2 faces" && blur.outside == 0 && light.outside == 0 && heavy.outside == 0, "a blur changes nothing outside the areas round the faces")
        check(rough[1] * 8 < roughness(was, faces[0]) && rough[0] >= rough[1] && rough[1] >= rough[2], "inside a face it is smooth, where the picture was full of detail, and smoother the higher the amount")
        check(average(blur.now, faces[1]).apart(from: average(was, faces[1])) <= 12, "and the blur is made of the colours that were there")
        // Just inside the area the blur has all but faded out; just inside the face it is whole.
        let edge = (165...175).map { y in blur.now[181, y].apart(from: was[181, y]) }.max() ?? 255
        print("     one pixel inside the area's edge the blur moves a colour by at most \(edge) of 255")
        check(edge <= 12, "the blur fades out towards the edge of its area instead of ending in a hard line")
    } else {
        check(false, "Blur Faces blurs faces")
    }

    // Faces at the edge of the picture, and off it.
    let edged = BlurFaces(finder: { _ in [CGRect(x: -40, y: 250, width: 100, height: 100), CGRect(x: 805, y: 100, width: 50, height: 50)] })
    if let made = run(edged, [photo]).first, let now = made.file.flatMap({ Pixels($0) }) {
        let side = CGRect(x: 0, y: 250, width: 60, height: 100)
        let moved = change(from: was, to: now) { x, y in x == 0 && y >= 250 && y < 350 }.count
        print("     a face running off the left side: neighbours up to \(roughness(now, side)) apart (\(roughness(was, side)) before), \(moved) of the 100 pixels on the very edge changed")
        let beside = change(from: was, to: now) { x, _ in x >= 700 }.count
        check(made.note == "1 face" && roughness(now, side) * 8 < roughness(was, side) && moved > 80, "a face that runs off the side is hidden right up to the side")
        check(beside == 0, "and one just off the picture is not counted, nor is anything hidden beside it")
    } else {
        check(false, "a face at the edge of the picture can be hidden")
    }
    let nobody = run(BlurFaces(finder: { _ in [] }), [photo]).first
    check(nobody?.failed == false && nobody?.note == "No faces found" && nobody?.file.flatMap { try? Data(contentsOf: $0) } == before, "a picture with no faces is passed on untouched, with the note \"No faces found\"")

    // The file stays what it was.
    let sideways = Fixture.photo("faces-turned.jpg", gps: true, turn: 6)
    let spot = CGRect(x: 800, y: 1200, width: 200, height: 200)
    if let file = run(BlurFaces(finder: { _ in [spot] }), [sideways], ["style": "block"]).first?.file, let turned = Pixels(sideways), let now = Pixels(file, upright: false) {
        check(kind(file) == .jpeg && now.width == 1200 && now.height == 1600 && turn(file) == 1 && place(file) == 51.5007 && camera(file) == "Dotbelt", "a photo taken sideways stays a JPEG, comes out upright and keeps its place and camera")
        let dark = now[900, 1300].prefix(3).max() ?? 255, far = [(0.1, 0.1), (0.9, 0.1), (0.1, 0.9)].map { now.patch($0.0, $0.1).apart(from: turned.patch($0.0, $0.1)) }.max() ?? 255
        check(dark <= 8 && far <= 6, "with the face hidden where it is in the photo as shown, and the rest as it was")
    } else {
        check(false, "a photo taken sideways can have a face hidden")
    }
    let wideFace = CGRect(x: 100, y: 75, width: 200, height: 150)
    let rich = deep("faces-deep.png")
    if let file = run(BlurFaces(finder: { _ in [wideFace] }), [rich]).first?.file, let old = Pixels(rich), let now = Pixels(file) {
        let depth = details(file)[kCGImagePropertyDepth] as? Int, colour = details(file)[kCGImagePropertyProfileName] as? String
        check(depth == 16 && colour?.contains("P3") == true, "a picture with deep, wide colour keeps it")
        let gap = average(now, wideFace.insetBy(dx: 40, dy: 30)).apart(from: average(old, wideFace.insetBy(dx: 40, dy: 30)))
        let outside = change(from: old, to: now) { x, y in !wideFace.insetBy(dx: -40, dy: -30).contains(CGPoint(x: x, y: y)) }.count
        print("     blurred in deep colour, the middle of the face is \(gap) of 255 from what it was on average, neighbours up to \(roughness(now, wideFace)) apart (\(roughness(old, wideFace)) before), \(outside) pixels changed outside its area")
        check(gap <= 4 && roughness(now, wideFace) <= roughness(old, wideFace) + 2 && outside == 0, "and its blur is of the right colours, in the right place")
    } else {
        check(false, "a picture with deep, wide colour can have a face hidden")
    }
    let grey = greyed("faces-grey.png")
    if let file = run(BlurFaces(finder: { _ in [wideFace] }), [grey]).first?.file, let old = Pixels(grey), let now = Pixels(file) {
        check(details(file)[kCGImagePropertyColorModel] as? String == "Gray" && roughness(now, wideFace) <= 6 && average(now, wideFace).apart(from: average(old, wideFace)) <= 12, "a black and white picture stays black and white, blurred the same way")
    } else {
        check(false, "a black and white picture can have a face hidden")
    }
    let clear = Fixture.photo("faces-clear.png", width: 800, height: 600, kind: .png, alpha: true)
    let corner = run(BlurFaces(finder: { _ in [CGRect(x: 0, y: 0, width: 100, height: 100)] }), [clear], ["style": "block"]).first?.file.flatMap { Pixels($0) }
    check(corner.map { $0[10, 10] == [0, 0, 0, 255] && $0[790, 10][3] == 0 && $0[400, 300][3] == 255 } == true, "in a see-through PNG a block is solid even over a clear corner, and the rest stays see-through")
    for (name, type) in [("faces-b.heic", UTType.heic), ("faces-b.tiff", .tiff)] {
        let made = run(tool, [Fixture.photo(name, width: 800, height: 600, kind: type)]).first?.file
        check(made.map { kind($0) == type && size(of: $0) == "800x600" } == true, "\(type.preferredFilenameExtension?.uppercased() ?? "") stays \(type.preferredFilenameExtension?.uppercased() ?? "")")
    }

    // The real finder. No photograph of anyone is used: the people are drawn from the emoji font.
    let real = BlurFaces()
    let unseen = run(real, [photo]).first
    check(unseen?.note == "No faces found" && unseen?.file.flatMap { try? Data(contentsOf: $0) } == before, "Vision finds no face in a picture of shapes, which is passed on untouched")
    var seen: [(emoji: String, face: CGRect)] = []
    for (emoji, name) in people {
        guard let found = try? BlurFaces.faces(in: person(emoji, side: 1024)) else { continue }
        print("     \(name), drawn 1024 square: \(found.map { "a face \(Int($0.width)) wide at \(Int($0.minX)), \(Int($0.minY))" }.joined(separator: ", "))\(found.isEmpty ? "no face" : "")")
        if found.count == 1 { seen.append((emoji, found[0])) }
    }
    check(!seen.isEmpty, "Vision finds the face of a person drawn large from the emoji font")
    if let first = seen.first {
        let drawn = saved(person(first.emoji, side: 1024), "faces-person.png")
        let area = first.face.insetBy(dx: -first.face.width * 0.2, dy: -first.face.height * 0.2).integral
        check(abs(first.face.midX - 512) < 120 && abs(first.face.midY - 512) < 220 && first.face.width > 200 && first.face.width < 700, "and the rectangle it gives is over the face: in the middle of the picture and a good part of its size")
        for style in ["blur", "pixels", "block"] {
            guard let made = run(real, [drawn], ["style": style]).first, let old = Pixels(drawn), let now = made.file.flatMap({ Pixels($0) }) else {
                check(false, "the real finder hides a drawn face with \(style)"); continue
            }
            let outside = change(from: old, to: now) { x, y in !area.contains(CGPoint(x: x, y: y)) }.count
            let inside = change(from: old, to: now, over: 40) { x, y in first.face.contains(CGPoint(x: x, y: y)) }.count
            print("     \(style): \(made.note), \(inside) pixels of the face changed a good deal, \(outside) changed outside its area")
            let gone = style == "block" ? shades(now, area) == 1 : style == "pixels" ? shades(now, area) <= 12 * 15 : roughness(now, first.face) * 4 < roughness(old, first.face)
            check(made.note == "1 face" && outside == 0 && inside > 2000 && gone,
                  "found by Vision, the drawn face is hidden with \(style == "pixels" ? "squares" : "a \(style)") and nothing else is touched")
        }
    }
    let crowd = (0..<12).map { saved(person(people[$0 % 3].emoji, side: 420 + $0 * 40), "faces-many-\($0).png") }
    let together = run(real, crowd)
    print("     a dozen drawn people at once: \(together.map(\.note))")
    check(sameAtOnce(real, crowd), "a dozen pictures searched by Vision at once come out the same as each done alone")
    check(sameAtOnce(tool, several("faces-many-drawn")), "and a dozen with faces to hide do too")

    check(run(tool, [Fixture.text("faces-not.png", "hello")]).first?.failed == true, "a file that is not a picture fails")
    check(before != nil && (try? Data(contentsOf: photo)) == before, "the original is unchanged")
}

// MARK: Reading these results back

/// What changed between two pictures: how many pixels, and the box round them.
private struct Change {
    var count = 0, left = Int.max, top = Int.max, right = -1, bottom = -1
    var width: Int { max(right - left + 1, 0) }
    var height: Int { max(bottom - top + 1, 0) }

    mutating func add(_ x: Int, _ y: Int) {
        count += 1
        left = min(left, x)
        right = max(right, x)
        top = min(top, y)
        bottom = max(bottom, y)
    }
}

/// The pixels of `now` that differ from `was` by more than `least` in any colour, among those `inside` allows.
private func change(from was: Pixels, to now: Pixels, over least: Int = 0, inside: ((Int, Int) -> Bool)? = nil) -> Change {
    var found = Change()
    guard was.width == now.width, was.height == now.height else { return found }
    for y in 0..<was.height {
        for x in 0..<was.width {
            let start = (y * was.width + x) * 4
            var most = 0
            for part in 0..<4 { most = max(most, abs(Int(was.bytes[start + part]) - Int(now.bytes[start + part]))) }
            if most > least, inside?(x, y) ?? true { found.add(x, y) }
        }
    }
    return found
}

/// The least and the most red any pixel of a picture has.
private func reds(_ pixels: Pixels) -> (least: Int, most: Int) {
    var least = 255, most = 0
    for index in 0..<pixels.width * pixels.height {
        least = min(least, Int(pixels.bytes[index * 4]))
        most = max(most, Int(pixels.bytes[index * 4]))
    }
    return (least, most)
}

/// The box round every pixel of a picture whose red, green and blue pass a test.
private func found(in pixels: Pixels, _ passes: (Int, Int, Int) -> Bool) -> Change {
    var found = Change()
    for y in 0..<pixels.height {
        for x in 0..<pixels.width {
            let start = (y * pixels.width + x) * 4
            if passes(Int(pixels.bytes[start]), Int(pixels.bytes[start + 1]), Int(pixels.bytes[start + 2])) { found.add(x, y) }
        }
    }
    return found
}

/// The box round everything red in a picture.
private func red(in pixels: Pixels) -> Change {
    found(in: pixels) { red, green, _ in red - green > 40 }
}

/// The pixels of a picture inside a rectangle measured from the top left.
private func walk(_ pixels: Pixels, in box: CGRect, _ body: (Int, Int) -> Void) {
    let whole = box.integral.intersection(CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height))
    guard !whole.isEmpty else { return }
    for y in Int(whole.minY)..<Int(whole.maxY) { for x in Int(whole.minX)..<Int(whole.maxX) { body(x, y) } }
}

/// How many different colours a part of a picture has.
private func shades(_ pixels: Pixels, _ box: CGRect) -> Int {
    var found = Set<UInt32>()
    walk(pixels, in: box) { x, y in
        let start = (y * pixels.width + x) * 4
        found.insert(UInt32(pixels.bytes[start]) << 16 | UInt32(pixels.bytes[start + 1]) << 8 | UInt32(pixels.bytes[start + 2]))
    }
    return found.count
}

/// The most any colour differs between two pixels side by side in a part of a picture.
private func roughness(_ pixels: Pixels, _ box: CGRect) -> Int {
    var most = 0
    let inner = box.integral.insetBy(dx: 1, dy: 1)
    walk(pixels, in: inner) { x, y in
        guard x + 1 < Int(inner.maxX) else { return }
        let start = (y * pixels.width + x) * 4
        for part in 0..<3 { most = max(most, abs(Int(pixels.bytes[start + part]) - Int(pixels.bytes[start + 4 + part]))) }
    }
    return most
}

/// The average colour of a part of a picture.
private func average(_ pixels: Pixels, _ box: CGRect) -> [Int] {
    var sums = [0, 0, 0], count = 0
    walk(pixels, in: box) { x, y in
        let start = (y * pixels.width + x) * 4
        for part in 0..<3 { sums[part] += Int(pixels.bytes[start + part]) }
        count += 1
    }
    return sums.map { $0 / max(count, 1) }
}

/// Everything a result holds: the bytes of a file, or of every file in a folder by its name.
private func contents(_ url: URL) -> [String: Data] {
    guard url.isFolder else { return ["": (try? Data(contentsOf: url)) ?? Data()] }
    var found: [String: Data] = [:]
    let walker = FileManager.default.enumerator(atPath: url.path)
    while let name = walker?.nextObject() as? String {
        let file = url.appendingPathComponent(name)
        if !file.isFolder { found[name] = (try? Data(contentsOf: file)) ?? Data() }
    }
    return found
}

/// Runs a tool on a dozen pictures at once, then on each alone, and says whether every result is the same.
private func sameAtOnce(_ tool: FileTool, _ inputs: [URL], _ changes: [String: String] = [:]) -> Bool {
    let together = run(tool, inputs, changes)
    guard inputs.count == 12, together.count == 12 else { return false }
    for (index, input) in inputs.enumerated() {
        guard let alone = run(tool, [input], changes).first, let one = together[index].file, let other = alone.file,
              !together[index].failed, !alone.failed, together[index].note == alone.note,
              one.lastPathComponent == other.lastPathComponent, !contents(one).isEmpty, contents(one) == contents(other)
        else {
            print("     \(input.lastPathComponent) came out differently: \(together[index].note)")
            return false
        }
    }
    return true
}

/// The pictures inside an icon file: how many pixels across each is, its dots to the inch, the
/// colours at its corners, and whether its very corner is see-through.
private func pictures(in url: URL) -> [(side: Int, dots: Int, look: String, clear: Bool)] {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return [] }
    return (0..<CGImageSourceGetCount(source)).compactMap { index in
        guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else { return nil }
        let about = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
        let width = image.width
        var bytes = [UInt8](repeating: 0, count: width * image.height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: width, height: image.height, bitsPerComponent: 8, bytesPerRow: width * 4, space: colours,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: image.height))
        }
        func pixel(_ x: Int, _ y: Int) -> [Int] { (0..<4).map { Int(bytes[(y * width + x) * 4 + $0]) } }
        let near = width / 5, far = width - 1 - near
        let look = [pixel(near, near), pixel(far, near), pixel(near, far), pixel(far, far)].map(name).joined(separator: " ")
        return (width, Int((about[kCGImagePropertyDPIWidth] as? Double ?? 72).rounded()), look, pixel(0, 0)[3] == 0)
    }
}

/// The names of the parts of an icns file, in the order they are stored.
private func parts(of url: URL) -> [String] {
    guard let data = try? Data(contentsOf: url), data.count >= 8, String(bytes: data.prefix(4), encoding: .ascii) == "icns" else { return [] }
    var found: [String] = [], at = 8
    while at + 8 <= data.count {
        let length = data[at + 4..<at + 8].reduce(0) { $0 << 8 | Int($1) }
        found.append(String(bytes: data[at..<at + 4], encoding: .macOSRoman) ?? "?")
        guard length >= 8 else { break }
        at += length
    }
    return found
}

/// The sizes a favicon's own list says it holds.
private func listed(in url: URL) -> [Int] {
    guard let data = try? Data(contentsOf: url), data.count >= 6, data[0] == 0, data[1] == 0, data[2] == 1, data[3] == 0 else { return [] }
    let count = Int(data[4]) | Int(data[5]) << 8
    return (0..<count).compactMap { index in
        let entry = 6 + index * 16
        guard entry + 16 <= data.count, data[entry] == data[entry + 1] else { return nil }
        return data[entry] == 0 ? 256 : Int(data[entry])
    }
}

/// The colour kind written in a PNG file: 2 is colour with nothing see-through, 6 is colour that can be.
private func colours(of url: URL) -> Int? {
    guard let data = try? Data(contentsOf: url), data.count > 25, data.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]) else { return nil }
    return Int(data[25])
}

/// A shape filled in white on black, 1024 square: how solid each pixel is.
private func shape(_ path: CGPath) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 1024 * 1024)
    bytes.withUnsafeMutableBytes { buffer in
        let context = CGContext(
            data: buffer.baseAddress, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 1024, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        )
        context?.setFillColor(gray: 1, alpha: 1)
        context?.addPath(path)
        context?.fillPath()
    }
    return bytes
}

// MARK: Pictures made for these checks

/// A picture saved at a quality of its own.
private func stored(_ image: CGImage, _ name: String, kind: UTType, quality: Double) -> URL {
    let url = Fixture.folder.appendingPathComponent(name)
    let target = CGImageDestinationCreateWithURL(url as CFURL, kind.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    CGImageDestinationFinalize(target)
    return url
}

/// A shaded red ball, 300 across, on a plain pale wall, with its middle at a point measured from the top left.
private func ball(_ name: String, width: Int, height: Int, at x: Int, _ y: Int) -> URL {
    saved(drawn(width, height) { context in
        fill(context, 0.93, 0.93, 0.9, CGRect(x: 0, y: 0, width: width, height: height))
        let shades = [
            CGColor(srgbRed: 1, green: 0.55, blue: 0.4, alpha: 1), CGColor(srgbRed: 0.75, green: 0.1, blue: 0.1, alpha: 1),
            CGColor(srgbRed: 0.35, green: 0.02, blue: 0.05, alpha: 1),
        ] as CFArray
        // A canvas counts up from the bottom.
        let middle = CGPoint(x: x, y: height - y)
        context.addEllipse(in: CGRect(x: middle.x - 150, y: middle.y - 150, width: 300, height: 300))
        context.clip()
        context.drawRadialGradient(
            CGGradient(colorsSpace: colours, colors: shades, locations: [0, 0.6, 1])!, startCenter: CGPoint(x: middle.x - 40, y: middle.y + 50),
            startRadius: 0, endCenter: middle, endRadius: 170, options: [.drawsAfterEndLocation]
        )
    }, name)
}

/// 1600 by 900 of one colour sliding gently into another, with nothing in it to look at.
private func sloped(_ name: String) -> URL {
    saved(drawn(1600, 900) { context in
        let ends = [CGColor(srgbRed: 0.1, green: 0.3, blue: 0.7, alpha: 1), CGColor(srgbRed: 0.95, green: 0.6, blue: 0.2, alpha: 1)] as CFArray
        context.drawLinearGradient(CGGradient(colorsSpace: colours, colors: ends, locations: [0, 1])!, start: .zero, end: CGPoint(x: 1600, y: 900), options: [])
    }, name)
}

/// A detailed picture, 400 by 300, on a white sheet of 520 by 380: 70 in from the left and 30 down from the top.
private func framed(_ name: String, kind: UTType = .png, quality: Double = 0.95) -> URL {
    stored(drawn(520, 380) { context in
        fill(context, 1, 1, 1, CGRect(x: 0, y: 0, width: 520, height: 380))
        context.draw(Fixture.drawing(width: 400, height: 300), in: CGRect(x: 70, y: 50, width: 400, height: 300))
    }, name, kind: kind, quality: quality)
}

/// 400 by 300: a detailed picture 220 tall with a black bar 40 tall above and below it.
private func barred(_ name: String) -> URL {
    saved(drawn(400, 300) { context in
        context.draw(Fixture.drawing(width: 400, height: 220), in: CGRect(x: 0, y: 40, width: 400, height: 220))
    }, name)
}

/// 300 by 260 of nothing, with a detailed picture of 200 by 150 in it, 60 from the left and 40 from the top.
private func padded(_ name: String) -> URL {
    let context = CGContext(
        data: nil, width: 300, height: 260, bitsPerComponent: 8, bytesPerRow: 0, space: colours, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.draw(Fixture.drawing(width: 200, height: 150), in: CGRect(x: 60, y: 70, width: 200, height: 150))
    return saved(context.makeImage()!, name)
}

/// 900 by 600 of black (0) or white (1).
private func shade(_ name: String, _ white: CGFloat) -> URL {
    saved(drawn(900, 600) { fill($0, white, white, white, CGRect(x: 0, y: 0, width: 900, height: 600)) }, name)
}

/// Red at the top left, green top right, blue bottom left and yellow bottom right, with a white
/// strip down each side if asked for.
private func quartered(_ name: String, width: Int, height: Int, strip: Int = 0) -> URL {
    saved(drawn(width, height) { context in
        fill(context, 1, 1, 1, CGRect(x: 0, y: 0, width: width, height: height))
        let half = CGFloat(width - strip * 2) / 2, tall = CGFloat(height) / 2, left = CGFloat(strip)
        // A canvas counts up from the bottom.
        fill(context, 1, 0, 0, CGRect(x: left, y: tall, width: half, height: tall))
        fill(context, 0, 1, 0, CGRect(x: left + half, y: tall, width: half, height: tall))
        fill(context, 0, 0, 1, CGRect(x: left, y: 0, width: half, height: tall))
        fill(context, 1, 1, 0, CGRect(x: left + half, y: 0, width: half, height: tall))
    }, name)
}

/// 400 by 300 in shades of grey alone, with plenty of detail.
private func greyed(_ name: String) -> URL {
    let context = CGContext(
        data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!,
        bitmapInfo: CGImageAlphaInfo.none.rawValue
    )!
    context.draw(Fixture.drawing(width: 400, height: 300), in: CGRect(x: 0, y: 0, width: 400, height: 300))
    return saved(context.makeImage()!, name)
}

/// A dozen detailed pictures, each a different size. `border` puts a white border round each.
private func several(_ name: String, border: Bool = false) -> [URL] {
    (0..<12).map { index in
        let width = 240 + index * 20, height = 200 + index * 12
        guard border else { return Fixture.photo("\(name)-\(index).png", width: width, height: height, kind: .png) }
        return saved(drawn(width + 40, height + 30) { context in
            fill(context, 1, 1, 1, CGRect(x: 0, y: 0, width: width + 40, height: height + 30))
            context.draw(Fixture.drawing(width: width, height: height), in: CGRect(x: 25, y: 10, width: width, height: height))
        }, "\(name)-\(index).png")
    }
}

/// People in the emoji font, by their code points, with what each is.
private let people: [(emoji: String, name: String)] = [
    ("\u{1F64E}", "a person pouting"), ("\u{1F46E}", "a police officer"), ("\u{1F9D1}\u{1F3FB}", "a person with light skin"),
    ("\u{1F481}\u{200D}\u{2640}\u{FE0F}", "a woman tipping her hand"),
]

/// A person drawn large from the emoji font in the middle of a plain backdrop.
private func person(_ emoji: String, side: Int) -> CGImage {
    drawn(side, side) { context in
        fill(context, 0.85, 0.85, 0.85, CGRect(x: 0, y: 0, width: side, height: side))
        let font = CTFontCreateWithName("Apple Color Emoji" as CFString, CGFloat(side) * 0.7, nil)
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, emoji as CFString, [kCTFontAttributeName: font] as CFDictionary))
        context.textPosition = .zero
        let ink = CTLineGetImageBounds(line, context)
        context.textPosition = CGPoint(x: (CGFloat(side) - ink.width) / 2 - ink.minX, y: (CGFloat(side) - ink.height) / 2 - ink.minY)
        CTLineDraw(line, context)
    }
}

// MARK: Beautify Screenshot, and hiding parts of a picture

/// A made-up screenshot, with where each piece of writing in it stands, in pixels from the top left.
private struct Mock {
    let url: URL
    let image: CGImage
    let placed: [(text: String, box: CGRect)]

    func box(_ text: String) -> CGRect { placed.first { $0.text == text }?.box ?? .zero }
}

/// The people in the made-up screenshot. None of them exists.
private let customers: [(name: String, mail: String, phone: String, owes: String)] = [
    ("Maria Keller", "maria.keller@example.com", "+1 (415) 555-0132", "$1,250.00"),
    ("Li Wei", "li.wei@example.com", "+44 20 7946 0958", "$980.50"),
    ("Anders Holm", "anders@holm.example", "+45 32 55 01 47", "$2,310.75"),
    ("Priya Raman", "priya.raman@example.org", "+91 80 5550 0199", "$415.00"),
    ("Tomas Novak", "t.novak@example.net", "+420 555 010 222", "$3,092.20"),
    ("Aiko Tanaka", "aiko@tanaka.example", "+81 3 5550 0164", "$760.40"),
    ("Samuel Okoro", "sam.okoro@example.com", "+234 555 0171", "$1,845.90"),
]

/// A made-up screenshot of an app's window, 960 by 640 points: a title bar with its three lights, a
/// sidebar, and a list of customers with their names, addresses, phone numbers and what they owe.
/// `scale` is how many pixels it has to a point (2 for a Retina screen), which the file says in its
/// dots per inch. `tint` is the colour of what is picked in it. `shadow` makes it as macOS saves a
/// window: on see-through edges, with rounded corners and a shadow of its own.
private func mock(_ name: String, scale: Int = 2, tint: [CGFloat] = [0.16, 0.45, 0.95], kind: UTType = .png, shadow: Bool = false) -> Mock {
    let wide: CGFloat = 960, tall: CGFloat = 640, edge: CGFloat = shadow ? 56 : 0
    let width = Int(wide + edge * 2) * scale, height = Int(tall + edge * 2) * scale
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: colours,
        bitmapInfo: (shadow ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue
    )!
    context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    context.translateBy(x: edge, y: edge)
    var placed: [(text: String, box: CGRect)] = []
    // Everything below is laid out from the top left, as a window is.
    func box(_ x: CGFloat, _ top: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: tall - top - h, width: w, height: h) }
    func paint(_ grey: CGFloat, _ area: CGRect, round: CGFloat = 0, colour: [CGFloat]? = nil, alpha: CGFloat = 1) {
        context.setFillColor(colour.map { CGColor(srgbRed: $0[0], green: $0[1], blue: $0[2], alpha: alpha) } ?? CGColor(srgbRed: grey, green: grey, blue: grey + (grey < 1 ? 0.01 : 0), alpha: alpha))
        context.addPath(CGPath(roundedRect: area, cornerWidth: round, cornerHeight: round, transform: nil))
        context.fillPath()
    }
    @discardableResult func write(_ words: String, _ x: CGFloat, _ top: CGFloat, size: CGFloat = 13, weight: NSFont.Weight = .regular, grey: CGFloat = 0.12, colour: NSColor? = nil, note: Bool = false) -> CGFloat {
        let text = NSAttributedString(string: words, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: colour ?? NSColor(srgbRed: grey, green: grey, blue: grey + 0.02, alpha: 1)])
        let line = CTLineCreateWithAttributedString(text), length = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        context.textPosition = CGPoint(x: x, y: tall - top - size)
        CTLineDraw(line, context)
        if note {
            let s = CGFloat(scale)
            placed.append((words, CGRect(x: (x + edge) * s, y: (top + edge - size * 0.1) * s, width: length * s, height: size * 1.35 * s)))
        }
        return length
    }
    let window = CGRect(x: 0, y: 0, width: wide, height: tall)
    if shadow {
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.45))
        paint(1, window, round: 11)
        context.restoreGState()
        context.addPath(CGPath(roundedRect: window, cornerWidth: 11, cornerHeight: 11, transform: nil))
        context.clip()
    }
    paint(1, window)
    // The sidebar, with its lights at the top.
    paint(0.945, box(0, 0, 210, tall))
    paint(0.86, box(210, 0, 1, tall))
    for (index, light) in [[1, 0.37, 0.34], [1, 0.74, 0.18], [0.16, 0.78, 0.25]].enumerated() {
        context.setFillColor(CGColor(srgbRed: light[0], green: light[1], blue: light[2], alpha: 1))
        context.fillEllipse(in: box(20 + CGFloat(index) * 20, 20, 12, 12))
    }
    write("WORKSPACE", 22, 62, size: 10.5, weight: .semibold, grey: 0.55)
    for (index, row) in ["Overview", "Customers", "Invoices", "Payments", "Reports"].enumerated() {
        let top = 84 + CGFloat(index) * 32
        if index == 1 { paint(0, box(10, top - 5, 190, 28), round: 7, colour: tint) }
        paint(0, box(22, top + 1, 15, 15), round: 4, colour: index == 1 ? [1, 1, 1] : tint, alpha: index == 1 ? 0.95 : 0.75)
        write(row, 47, top, weight: index == 1 ? .semibold : .regular, colour: index == 1 ? .white : nil)
    }
    write("TEAMS", 22, 264, size: 10.5, weight: .semibold, grey: 0.55)
    for (index, row) in ["Northern region", "Southern region", "Partners"].enumerated() {
        paint(0.78, box(24, 288 + CGFloat(index) * 30 + 3, 11, 11), round: 5.5)
        write(row, 47, 286 + CGFloat(index) * 30, grey: 0.25)
    }
    // The bar across the top of the list.
    paint(0.975, box(211, 0, wide - 211, 52))
    paint(0.87, box(211, 52, wide - 211, 1))
    write("Customers", 232, 16, size: 15, weight: .semibold)
    paint(0.93, box(wide - 250, 13, 160, 26), round: 7)
    write("Search", wide - 238, 18, size: 12.5, grey: 0.6)
    paint(0, box(wide - 78, 13, 60, 26), round: 7, colour: tint)
    write("New", wide - 62, 18, size: 12.5, weight: .semibold, colour: .white)
    // The list.
    write("7 customers  ·  $10,654.75 outstanding", 232, 72, size: 12.5, grey: 0.5)
    for (words, x) in [("NAME", 232), ("EMAIL", 400), ("PHONE", 612), ("BALANCE", 790)] as [(String, CGFloat)] {
        write(words, x, 108, size: 10.5, weight: .semibold, grey: 0.55)
    }
    paint(0.9, box(232, 128, wide - 232 - 22, 1))
    for (index, person) in customers.enumerated() {
        let top = 140 + CGFloat(index) * 44
        if index % 2 == 1 { paint(0.972, box(222, top - 6, wide - 222 - 12, 44), round: 8) }
        paint(0, box(232, top + 3, 26, 26), round: 13, colour: tint, alpha: 0.16 + 0.07 * CGFloat(index % 3))
        write(String(person.name.prefix(1)), 240, top + 9, size: 12, weight: .bold, colour: NSColor(srgbRed: tint[0] * 0.8, green: tint[1] * 0.8, blue: tint[2] * 0.8, alpha: 1))
        write(person.name, 268, top + 8, weight: .medium, note: true)
        write(person.mail, 400, top + 8, grey: 0.3, note: true)
        write(person.phone, 612, top + 8, grey: 0.3, note: true)
        let owed = write(person.owes, 790, top + 8, weight: .medium, note: true)
        if index == 2 || index == 4 {
            paint(0, box(800 + owed, top + 8, 44, 18), round: 9, colour: [0.95, 0.35, 0.3], alpha: 0.15)
            write("Late", 809 + owed, top + 10.5, size: 10.5, weight: .semibold, colour: NSColor(srgbRed: 0.8, green: 0.2, blue: 0.18, alpha: 1))
        }
    }
    // What came in each month, as a row of bars along the bottom.
    write("Received this year", 232, 468, size: 12.5, weight: .semibold)
    for (index, month) in [0.35, 0.5, 0.42, 0.66, 0.58, 0.8, 0.72, 0.9, 0.62, 0.78, 0.95, 0.7].enumerated() {
        let high = 112 * CGFloat(month)
        paint(0, box(232 + CGFloat(index) * 58, 612 - high, 40, high), round: 5, colour: tint, alpha: index == 10 ? 1 : 0.32)
    }
    let image = context.makeImage()!
    return Mock(url: saved(image, name, kind: kind, [kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale]), image: image, placed: placed)
}

/// How many dots to the inch a picture file says it has, or 0 when it does not say.
private func dots(_ url: URL) -> Int {
    Int(((details(url)[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 0).rounded())
}

private func checkBeautifyScreenshot() {
    section("Beautify Screenshot")
    let tool = BeautifyScreenshot()
    let shot = mock("beautify.png"), plain = mock("beautify-plain.png", scale: 1), red = mock("beautify-red.png", scale: 1, tint: [0.9, 0.2, 0.25])
    let framed = mock("beautify-window.png", shadow: true), photo = mock("beautify-photo.jpg", scale: 1, kind: .jpeg)
    let grey = shade("beautify-grey.png", 1), rich = deep("beautify-deep.png")
    let before = try? Data(contentsOf: shot.url)
    guard let was = Pixels(shot.url) else { check(false, "the made-up screenshot can be read"); return }
    let width = 1920, height = 1280
    check(was.width == width && was.height == height && dots(shot.url) == 144 && dots(plain.url) == 72 && Pixels(plain.url)?.width == 960, "(the made-up screenshot is 1920 by 1280 at 144 dots per inch, as a Retina screen saves one, and 960 by 640 at 72)")

    let names = BeautifyScreenshot.backgrounds
    check(tool.options.map(\.key) == ["background", "room", "corners", "shape"] && names.map(\.key) == ["dusk", "ocean", "sunset", "meadow", "dark", "light", "match"] && names.filter { $0.colours.count == 2 && $0.colours[0] != $0.colours[1] }.count == 4, "Beautify Screenshot offers a background (four blends of two colours, plain dark, plain light, and one from the picture), room, corners and a shape")
    check(tool.info.summary.count <= 60 && tool.verb == "Beautify" && tool.doing == "Beautifying" && tool.accepts == [.image] && !tool.together && tool.lanes == 6, "it has a short summary and its own words, and works on six pictures at a time")

    /// The new picture, and whether every pixel of the screenshot is in it unchanged, the corners
    /// (a square `corner` pixels on a side at each) aside.
    func made(_ changes: [String: String], of source: Mock = shot) -> (file: URL, now: Pixels, note: String)? {
        guard let output = run(tool, [source.url], changes).first, let file = output.file, let now = Pixels(file) else { return nil }
        return (file, now, output.note)
    }
    func intact(_ now: Pixels, _ old: Pixels, corner: Int) -> Int {
        let x0 = (now.width - old.width) / 2, y0 = (now.height - old.height) / 2
        guard x0 >= 0, y0 >= 0 else { return -1 }
        var wrong = 0
        for y in 0..<old.height {
            for x in 0..<old.width where !((x < corner || x >= old.width - corner) && (y < corner || y >= old.height - corner)) {
                let here = (y * old.width + x) * 4, there = ((y + y0) * now.width + x + x0) * 4
                if old.bytes[here] != now.bytes[there] || old.bytes[here + 1] != now.bytes[there + 1] || old.bytes[here + 2] != now.bytes[there + 2] { wrong += 1 }
            }
        }
        return wrong
    }
    // Nine parts in a hundred of the side of a square as large as the screenshot.
    let pad = Int((0.09 * (Double(width) * Double(height)).squareRoot()).rounded()), small = Int((0.09 * (960.0 * 640.0).squareRoot()).rounded())

    guard let usual = made([:]) else { check(false, "Beautify Screenshot makes a picture"); return }
    print("     \(width) × \(height) with \(pad) pixels of room became \(usual.note), \(Bytes.text(shot.url.bytes)) became \(Bytes.text(usual.file.bytes))")
    check(usual.now.width == width + 2 * pad && usual.now.height == height + 2 * pad && usual.note == "\(width + 2 * pad) × \(height + 2 * pad)" && usual.file.lastPathComponent == "beautify.png" && kind(usual.file) == .png, "it saves a PNG with the same room on every side: \(usual.note)")
    check(dots(usual.file) == 144 && made([:], of: plain).map { dots($0.file) == 72 && $0.now.width == 960 + 2 * small } == true, "a Retina screenshot stays Retina: 144 dots per inch in, 144 out, and 72 stays 72")
    check(intact(usual.now, was, corner: 24) == 0, "the screenshot's own pixels are in it one for one, unchanged, all but its very corners")
    check(usual.now[2, 2].prefix(3).elementsEqual([0x8E, 0x9B, 0xF5]) { abs($0 - $1) <= 3 } && usual.now[usual.now.width - 3, usual.now.height - 3].prefix(3).elementsEqual([0xD9, 0x8B, 0xC4]) { abs($0 - $1) <= 3 }, "the background runs from one colour at the top left to another at the bottom right: \(usual.now[2, 2].prefix(3)) to \(usual.now[usual.now.width - 3, usual.now.height - 3].prefix(3))")

    // Corners: see-through to the background, and as round as asked.
    if let dark = made(["background": "dark"]), let square = made(["background": "dark", "corners": "0"]), let round = made(["background": "dark", "corners": "40"]) {
        let x0 = pad, y0 = pad
        let far = [(x0, y0), (x0 + width - 1, y0), (x0, y0 + height - 1), (x0 + width - 1, y0 + height - 1)]
        check(far.allSatisfy { dark.now[$0.0, $0.1].prefix(3).allSatisfy { $0 < 45 } } && was[0, 0][0] > 200 && square.now[x0, y0] == was[0, 0] && intact(square.now, was, corner: 0) == 0, "at each corner of the screenshot the background shows through; with corners at 0 the screenshot is there to its last pixel")
        // 12 points is 24 pixels here and 40 points is 80: a pixel 20 in from the corner both ways is inside the one curve and outside the other.
        check(dark.now[x0 + 20, y0 + 20] == was[20, 20] && round.now[x0 + 20, y0 + 20].prefix(3).allSatisfy { $0 < 45 } && round.now[x0 + 60, y0 + 60] == was[60, 60] && intact(round.now, was, corner: 80) == 0, "Corners is in points: 40 of them round a Retina screenshot's corners by 80 pixels")
        let single = made(["background": "dark", "corners": "40"], of: plain)
        check(single.map { $0.now[small + 10, small + 10].prefix(3).allSatisfy { $0 < 45 } && $0.now[small + 30, small + 30][0] > 200 } == true, "and one at 72 dots per inch by 40")
    } else {
        check(false, "Beautify Screenshot rounds corners")
    }

    // The shadow, seen on a plain light background.
    if let light = made(["background": "light"]) {
        let paper = [0xF1, 0xF2, 0xF5], middle = light.now.width / 2
        func darker(_ x: Int, _ y: Int) -> Int { paper[1] - light.now[x, y][1] }
        let below = darker(middle, pad + height + 6), above = darker(middle, pad - 7), beside = darker(pad - 7, light.now.height / 2)
        print("     on light paper the shadow darkens it by \(below) of 255 just below, \(above) just above and \(beside) beside; \(darker(3, 3)) at the picture's corner and \(darker(middle, light.now.height - 2)) at its bottom edge")
        check(below >= 25 && above >= 3 && below > above * 2 && beside > above && darker(3, 3) <= 1 && darker(middle, light.now.height - 2) <= 6, "a soft shadow lies round the screenshot, heaviest below it, and fades out before the edge of the picture")
        check(light.now[2, 2].prefix(3).elementsEqual(paper) && intact(light.now, was, corner: 24) == 0, "and the plain backgrounds are one colour")
    } else {
        check(false, "Beautify Screenshot draws a shadow")
    }

    // Room and shape.
    let rooms = ["2", "9", "30"].compactMap { made(["room": $0])?.now }.map { ($0.width - width) / 2 }
    check(rooms == [2, 9, 30].map { Int((Double($0) / 100 * (Double(width) * Double(height)).squareRoot()).rounded()) }, "Room sets how much background shows: \(rooms) pixels a side at 2, 9 and 30")
    var shapes: [String] = []
    for (shape, across, down) in [("16:9", 16, 9), ("square", 1, 1), ("4:3", 4, 3)] {
        guard let cut = made(["shape": shape]) else { shapes.append("none"); continue }
        let exact = cut.now.width * down == cut.now.height * across, holds = cut.now.width >= width + 2 * pad && cut.now.height >= height + 2 * pad
        let snug = cut.now.width - (width + 2 * pad) < across || cut.now.height - (height + 2 * pad) < down
        shapes.append("\(cut.now.width)x\(cut.now.height)" + (exact && holds && snug && intact(cut.now, was, corner: 24) == 0 ? "" : " wrong"))
    }
    check(shapes.allSatisfy { !$0.hasSuffix("wrong") && $0 != "none" }, "16:9, Square and 4:3 make the whole picture exactly that shape, no larger than it must be, with the screenshot in the middle: \(shapes)")

    // The backgrounds.
    var seen: [String] = []
    for background in names where background.colours.count == 2 {
        guard let now = made(["background": background.key, "room": "5"], of: plain)?.now else { continue }
        let first = now[1, 1].prefix(3), last = now[now.width - 2, now.height - 2].prefix(3)
        func near(_ colour: ArraySlice<Int>, _ hex: UInt32) -> Bool { colour.elementsEqual([Int(hex >> 16) & 0xFF, Int(hex >> 8) & 0xFF, Int(hex) & 0xFF]) { abs($0 - $1) <= 4 } }
        if near(first, background.colours[0]), near(last, background.colours[1]) { seen.append(background.key) }
    }
    check(seen == ["dusk", "ocean", "sunset", "meadow", "dark", "light"], "each named background has its own colours: \(seen)")
    let blue = BeautifyScreenshot.tones(of: plain.image), warm = BeautifyScreenshot.tones(of: red.image), none = (try? Picture.load(grey)).map { BeautifyScreenshot.tones(of: $0) } ?? []
    func parts(_ hex: UInt32) -> [Int] { [Int(hex >> 16) & 0xFF, Int(hex >> 8) & 0xFF, Int(hex) & 0xFF] }
    print("     colours taken from a screenshot with blue in it: \(blue.map { String(format: "#%06X", $0) }), with red: \(warm.map { String(format: "#%06X", $0) }), with none: \(none.map { String(format: "#%06X", $0) })")
    check(blue.count == 2 && parts(blue[0])[2] > parts(blue[0])[0] + 40 && warm.count == 2 && parts(warm[0])[0] > parts(warm[0])[2] + 40 && none == [0x9BB0C9, 0x66789A], "\"From the picture\" takes blues from a screenshot with blue in it, reds from one with red, and a quiet blue-grey from one with no colour")
    let matched = made(["background": "match"], of: red)?.now
    check(matched.map { $0[1, 1].prefix(3).elementsEqual(parts(warm[0])) { abs($0 - $1) <= 4 } && $0[$0.width - 2, $0.height - 2].prefix(3).elementsEqual(parts(warm[1])) { abs($0 - $1) <= 4 } } == true, "and those are the colours the background is drawn in")

    // A window saved with see-through edges and a shadow of its own.
    if let own = made(["background": "dark"], of: framed), let whole = Pixels(framed.url) {
        let edge = 112, x0 = (own.now.width - width) / 2, y0 = (own.now.height - height) / 2
        var wrong = 0
        for (x, y) in [(40, 40), (width / 2, 3), (3, height / 2), (width - 4, height - 60), (width / 2, height - 3), (700, 500), (1500, 900)] where own.now[x0 + x, y0 + y] != whole[edge + x, edge + y] { wrong += 1 }
        check(whole.width == width + 2 * edge && whole[5, 5][3] == 0 && whole[edge + 300, edge + height + 20][3] > 20 && own.now.width == width + 2 * pad && own.now.height == height + 2 * pad && wrong == 0, "a window saved with see-through edges and its own shadow is taken down to the window first: \(whole.width) × \(whole.height) became \(own.note), the same as without them")
        check(own.now[x0, y0].prefix(3).allSatisfy { $0 < 45 } && own.now[x0 + 2, y0 + 2].prefix(3).allSatisfy { $0 < 45 }, "and none of its old shadow is left in its corners")
    } else {
        check(false, "Beautify Screenshot takes a window with see-through edges")
    }

    // Other kinds of picture.
    let fromPhoto = made([:], of: photo)
    check(fromPhoto.map { $0.file.lastPathComponent == "beautify-photo.png" && kind($0.file) == .png && $0.now.width == 960 + 2 * small } == true, "a JPEG comes out as a PNG too")
    let wide = run(tool, [rich]).first?.file
    check(wide.map { details($0)[kCGImagePropertyDepth] as? Int == 16 && (details($0)[kCGImagePropertyProfileName] as? String)?.contains("P3") == true } == true, "a picture with deep, wide colour keeps it")
    let wrong = run(tool, [Fixture.text("beautify-not.png", "hello"), plain.url])
    check(wrong.count == 2 && wrong[0].failed && wrong[0].note == "This is not a picture that can be opened." && !wrong[1].failed, "a file that is not a picture fails by itself: \(wrong.first?.note ?? "")")
    check(sameAtOnce(tool, several("beautify-many"), ["shape": "16:9", "background": "match"]), "a dozen pictures at once come out the same as each done alone")
    check(before != nil && (try? Data(contentsOf: shot.url)) == before, "the original is unchanged")
}

/// A picture in hand saved as a PNG among the made-up files, and read back pixel by pixel.
private func pixels(of image: CGImage?, as name: String) -> Pixels? {
    guard let image else { return nil }
    return Pixels(saved(image, name))
}

private func checkRedaction() {
    section("Redact Image")
    let room = scratch.appendingPathComponent("redaction-room", isDirectory: true)
    let shot = mock("redact.png"), photo = mock("redact-photo.jpg", scale: 1, kind: .jpeg)
    let before = try? Data(contentsOf: shot.url)
    guard let was = Pixels(shot.url) else { check(false, "the made-up screenshot can be read"); return }
    check(Redaction.styles.map(\.0) == ["blur", "pixels", "block"] && BlurFaces().options.first.map { option -> Bool in
        if case .pick(let choices) = option.kind { return choices.map(\.0) == Redaction.styles.map(\.0) }
        return false
    } == true, "parts of a picture are hidden the three ways Blur Faces offers: blurred, in squares, or under a block")

    // Finding the writing.
    let started = Date()
    let lines = (try? Redaction.lines(in: shot.image)) ?? []
    print("     Vision read \(lines.count) lines of the made-up screenshot in \(String(format: "%.1f", Date().timeIntervalSince(started))) seconds, such as \(lines.prefix(40).map(\.text).filter { $0.contains("Keller") || $0.contains("7946") })")
    func line(for text: String) -> Redaction.Line? {
        let place = shot.box(text)
        return lines.first { $0.box.contains(CGPoint(x: place.midX, y: place.midY)) }
    }
    let unread = shot.placed.filter { line(for: $0.text)?.text != $0.text }.map(\.text)
    let loose = shot.placed.filter { place in line(for: place.text).map { $0.box.minX <= place.box.minX + 2 && $0.box.maxX >= place.box.maxX - 2 && $0.box.height < place.box.height * 2 } != true }.map(\.text)
    check(shot.placed.count == 28 && unread.count <= 1, "\"Find text\" reads every name, address, phone number and amount in it as a line of its own \(unread)")
    check(loose.isEmpty && lines.allSatisfy { $0.box.minX >= 0 && $0.box.maxX <= 1920 && $0.box.minY >= 0 && $0.box.maxY <= 1280 && $0.box == $0.box.integral }, "and puts a box round each that takes in the whole line and no more than the line, in whole pixels \(loose)")

    // Hiding: the names and the phone numbers, each in its box.
    let secrets = customers.flatMap { [$0.name, $0.phone] }, open = customers.flatMap { [$0.mail, $0.owes] }
    let boxes = secrets.compactMap { line(for: $0)?.box }
    func inside(_ x: Int, _ y: Int) -> Bool { boxes.contains { $0.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) } }
    var read: [String: [String]] = [:]
    for (style, name) in Redaction.styles {
        guard boxes.count == 14, let made = try? Redaction.hidden(boxes, in: shot.image, style: style, workroom: room), let now = pixels(of: made, as: "redact-\(style).png") else {
            check(false, "a part of a picture can be hidden with \(name)"); continue
        }
        let outside = change(from: was, to: now) { x, y in !inside(x, y) }.count
        let changed = boxes.map { box in change(from: was, to: now, over: 30) { x, y in box.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) }.count }
        read[style] = ((try? Redaction.lines(in: made)) ?? []).map(\.text)
        let stillThere = secrets.filter { secret in read[style]?.contains { $0.contains(secret) } == true }
        print("     \(name): \(changed.reduce(0, +)) pixels changed a good deal inside the 14 boxes (the least in one box \(changed.min() ?? 0)), \(outside) outside; Vision still reads \(stillThere.count) of the 14")
        var gone = false
        switch style {
        case "block": gone = boxes.allSatisfy { shades(now, $0) == 1 } && boxes.allSatisfy { now[Int($0.midX), Int($0.midY)] == [0, 0, 0, 255] && now[Int($0.minX), Int($0.minY)] == [0, 0, 0, 255] && now[Int($0.maxX) - 1, Int($0.maxY) - 1] == [0, 0, 0, 255] }
        case "pixels":
            // Squares: along the middle of a box the colour changes only every few pixels.
            gone = boxes.allSatisfy { box in
                let y = Int(box.midY), steps = (Int(box.minX) + 1..<Int(box.maxX)).filter { now[$0, y] != now[$0 - 1, y] }.count
                return steps >= 1 && steps <= Int(box.width) / 5 + 1
            }
        default: gone = boxes.allSatisfy { roughness(now, $0.insetBy(dx: 2, dy: 2)) * 3 < roughness(was, $0.insetBy(dx: 2, dy: 2)) }
        }
        check(outside == 0, "\(name): not a pixel outside the boxes is touched")
        check(changed.allSatisfy { $0 > 40 } && gone, "\(name): inside every box the pixels are changed, right up to its edges, and the letters are gone")
        check(stillThere.isEmpty && open.filter { text in read[style]?.contains(text) == true }.count >= 13, "\(name): Vision can no longer read any of the hidden names and numbers, and still reads what was left alone")
    }

    // Boxes that are off the picture, or nothing at all.
    let same = try? Redaction.hidden([], in: shot.image, style: "block", workroom: room), off = try? Redaction.hidden([CGRect(x: 2000, y: 100, width: 50, height: 50), CGRect(x: 10, y: 10, width: 0, height: 40)], in: shot.image, style: "block", workroom: room)
    let edge = pixels(of: try? Redaction.hidden([CGRect(x: 1900, y: 1250, width: 80, height: 80), CGRect(x: -30, y: -30, width: 50.4, height: 49.6)], in: shot.image, style: "block", workroom: room), as: "redact-edge.png")
    check(same === shot.image && off === shot.image, "with no boxes, or boxes wholly off the picture, the picture comes back as it is")
    check(edge.map { change(from: was, to: $0).count == 20 * 30 + 21 * 20 && $0[1919, 1279] == [0, 0, 0, 255] && $0[0, 0] == [0, 0, 0, 255] && $0[20, 19] == [0, 0, 0, 255] && $0[21, 20] == was[21, 20] } == true, "a box that runs off the picture hides the part that is on it; a box is taken out to whole pixels")

    // Saving a copy.
    let copy = scratch.appendingPathComponent("out/redact-copy.png"), jpeg = scratch.appendingPathComponent("out/redact-copy.jpg"), turnedCopy = scratch.appendingPathComponent("out/redact-turned.jpg")
    try? FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
    let savedPNG: ()? = try? Redaction.save(boxes, of: shot.url, to: copy, style: "block", workroom: room)
    check(savedPNG != nil && kind(copy) == .png && dots(copy) == 144 && Pixels(copy).map { now in change(from: was, to: now) { x, y in !inside(x, y) }.count == 0 && boxes.allSatisfy { shades(now, $0) == 1 } } == true, "a saved copy of a PNG is a PNG at the same dots per inch, changed inside the boxes and nowhere else")
    let half = boxes.map { CGRect(x: $0.minX / 2, y: $0.minY / 2, width: $0.width / 2, height: $0.height / 2).integral }
    let savedJPEG: ()? = try? Redaction.save(half, of: photo.url, to: jpeg, style: "block", workroom: room)
    if savedJPEG != nil, let old = Pixels(photo.url), let now = Pixels(jpeg) {
        let far = change(from: old, to: now, over: 24) { x, y in !half.contains { $0.insetBy(dx: -16, dy: -16).contains(CGPoint(x: x, y: y)) } }.count
        check(kind(jpeg) == .jpeg && now.width == 960 && half.allSatisfy { now[Int($0.midX), Int($0.midY)].prefix(3).allSatisfy { $0 < 12 } } && far * 1000 < now.width * now.height, "a JPEG stays a JPEG: black where it was hidden, and elsewhere as it was but for being saved again (\(far) of its \(now.width * now.height) other pixels are more than a tenth off)")
    } else {
        check(false, "a copy of a JPEG can be saved")
    }
    let sideways = Fixture.photo("redact-turned.jpg", gps: true, turn: 6)
    let savedTurned: ()? = try? Redaction.save([CGRect(x: 800, y: 1200, width: 200, height: 200)], of: sideways, to: turnedCopy, style: "block", workroom: room)
    check(savedTurned != nil && kind(turnedCopy) == .jpeg && turn(turnedCopy) == 1 && place(turnedCopy) == 51.5007 && camera(turnedCopy) == "Dotbelt" && Pixels(turnedCopy, upright: false).map { $0.width == 1200 && $0.height == 1600 && $0[900, 1300].prefix(3).allSatisfy { $0 < 12 } } == true, "boxes are measured on a photo as it is shown: one taken sideways comes out upright with the right part hidden, and keeps its place and camera")
    func refusal(_ work: () throws -> Void) -> String {
        do { try work() } catch { return error.localizedDescription }
        return "saved"
    }
    check(refusal { try Redaction.save(boxes, of: shot.url, to: shot.url, style: "block", workroom: room) } == "The copy needs a place of its own." && refusal { try Redaction.save(boxes, of: Fixture.text("redact-not.png", "hello"), to: copy, style: "block", workroom: room) } == "This is not a picture that can be opened.", "it will not save over the picture itself, and says so when a file is no picture")

    // Faces, found as Blur Faces finds them. The person is drawn from the emoji font.
    let drawn = person(people[0].emoji, side: 1024)
    let faces = (try? Redaction.faces(in: drawn)) ?? [], plain = (try? BlurFaces.faces(in: drawn)) ?? []
    let covered = pixels(of: try? Redaction.hidden(faces, in: drawn, style: "block", workroom: room), as: "redact-face.png")
    check(faces.count == 1 && plain.count == 1 && faces[0] == BlurFaces.widened(plain[0]).integral && covered.map { shades($0, faces[0]) == 1 } == true && ((try? Redaction.faces(in: shot.image)) ?? [CGRect.zero]).isEmpty, "\"Find faces\" gives a box round a face, hair and chin included, and none where there is no face: \(faces.map { "\(Int($0.width)) wide at \(Int($0.minX)), \(Int($0.minY))" })")

    // Many at once, and nothing left lying about.
    let alone = (0..<12).map { index in (try? Redaction.hidden([boxes[index]], in: shot.image, style: Redaction.styles[index % 3].0, workroom: room))?.dataProvider?.data as Data? }
    var together = [Data?](repeating: nil, count: 12)
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: 12) { index in
        let made = (try? Redaction.hidden([boxes[index]], in: shot.image, style: Redaction.styles[index % 3].0, workroom: room))?.dataProvider?.data as Data?
        lock.lock()
        together[index] = made
        lock.unlock()
    }
    check(alone.allSatisfy { $0 != nil } && together == alone, "a dozen pictures worked on at once come out the same as each done alone")
    let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: room.path)) ?? ["?"]
    check(leftovers.isEmpty, "nothing is left where the picture was laid while it was worked on \(leftovers)")
    check(before != nil && (try? Data(contentsOf: shot.url)) == before, "the original is unchanged")
}
