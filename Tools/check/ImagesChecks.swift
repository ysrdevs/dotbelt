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
}

private func checkConvert() {
    section("Convert Images")
    let tool = ConvertImages()
    // Taken with the camera on its side: stored 1600 wide, shown 1200 wide.
    let photo = Fixture.photo("convert-a.jpg", gps: true, turn: 6)
    let before = try? Data(contentsOf: photo)

    let choices: [String] = { if case .pick(let all) = tool.options[0].kind { return all.map(\.0) } else { return [] } }()
    print("     choices: \(choices.joined(separator: ", "))")
    check(Array(choices.prefix(4)) == ["jpeg", "png", "heic", "tiff"], "Convert Images offers JPEG, PNG, HEIC and TIFF")
    check(choices.contains("webp") == ImageKinds.writable.contains(.webP), "WebP is offered only if this Mac can write it (here it \(ImageKinds.writable.contains(.webP) ? "can" : "cannot"))")
    let shown = { (format: String) in tool.options[1].when?(Settings(["format": format])) ?? true }
    check(shown("jpeg") && shown("heic") && !shown("png") && !shown("tiff"), "the quality slider shows for JPEG and HEIC and hides for PNG and TIFF")

    let png = run(tool, [photo], ["format": "png"]).first
    if let file = png?.file, let was = Pixels(photo), let now = Pixels(file, upright: false) {
        check(file.lastPathComponent == "convert-a.png" && kind(file) == .png, "a JPEG becomes a PNG with the same name")
        check(now.width == 1200 && now.height == 1600 && turn(file) == 1, "a photo taken sideways comes out upright in its pixels, 1200 by 1600")
        print("     furthest any colour moved from the original: \(now.furthest(from: was)) of 255")
        check(now.furthest(from: was) <= 1, "it is the same picture, pixel for pixel, the right way up")
        check(place(file) == 51.5007 && camera(file) == "Dotkit" && taken(file) == "2026:01:02 03:04:05", "the place, camera and date are kept")
    } else {
        check(false, "a JPEG becomes a PNG")
    }

    for (format, type) in [("jpeg", UTType.jpeg), ("heic", .heic), ("tiff", .tiff)] {
        let made = run(tool, [photo], ["format": format]).first?.file
        let good = made.map { kind($0) == type && Picture.size($0)?.width == 1200 && turn($0) == 1 && place($0) == 51.5007 && camera($0) == "Dotkit" } ?? false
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
        check(place(file) == 51.5007 && camera(file) == "Dotkit", "and keeps its place and camera")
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
        check(place(file) == 51.5007 && camera(file) == "Dotkit", "its place and camera are kept")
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
    check(place(photo) == 51.5007 && camera(photo) == "Dotkit" && taken(photo) != nil && turn(photo) == 6, "the photo to clean has a place, a camera, a date and was taken sideways")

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
        check(camera(file) == "Dotkit" && taken(file) == "2026:01:02 03:04:05" && turn(file) == 6, "and keeps the camera, the date and the way up")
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
            check(camera(file) == "Dotkit" && taken(file) != nil && press[kCGImagePropertyIPTCKeywords] != nil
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
            kCGImagePropertyTIFFMake: "Dotkit", kCGImagePropertyTIFFModel: "Check Camera", kCGImagePropertyTIFFSoftware: "Check 1.0",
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
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Dotkit"] as [CFString: Any],
        ] as CFDictionary)
    }
    CGImageDestinationFinalize(target)
    return url
}
