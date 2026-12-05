// Checks for the two kinds of file macOS cannot write and Dotbelt can: WebP, written by libwebp, and
// MP3, written by LAME. Both come as libraries built from the sources in Vendor. When they have not
// been built, the checks say so, and check instead that the tools do not offer what they cannot do.
//
//   Vendor/build.sh build/codecs
//   swiftc -O -j16 -D ONLY_CODECS Dotbelt/Core/Kit/*.swift Dotbelt/Core/Images/*.swift Dotbelt/Core/Media/*.swift \
//     Tools/check/Support.swift Tools/check/CodecsChecks.swift Tools/check/main.swift -o /tmp/dotbelt-check-codecs

import AVFoundation
import AudioToolbox
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// A picture file's pixels: red, green, blue and how solid, a byte each, with nothing dimmed.
private func pixels(_ url: URL?) -> (width: Int, height: Int, bytes: [UInt8])? {
    guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        return nil
    }
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = CGContext(
        data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return (image.width, image.height, bytes)
}

/// How far apart two pictures of one size are, on average, for each colour of each pixel.
private func apart(_ one: URL?, _ two: URL?) -> Double {
    guard let a = pixels(one), let b = pixels(two), a.width == b.width, a.height == b.height else { return 255 }
    var total = 0
    for index in 0..<a.bytes.count { total += abs(Int(a.bytes[index]) - Int(b.bytes[index])) }
    return Double(total) / Double(a.bytes.count)
}

/// The kind of file a picture really is, read from its bytes.
private func kind(_ url: URL?) -> String {
    guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return "" }
    return (CGImageSourceGetType(source) as String?) ?? ""
}

/// A sound file as it really is: how it is stored, its rate and channels, how loud, and its pitch,
/// told by how often the wave crosses nought.
private func heard(_ url: URL?) -> (form: AudioFormatID, rate: Double, channels: Int, level: Double, pitch: Double, seconds: Double) {
    guard let url, let file = try? AVAudioFile(forReading: url) else { return (0, 0, 0, 0, 0, 0) }
    let form = file.fileFormat.streamDescription.pointee.mFormatID
    let count = AVAudioFrameCount(file.length)
    guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count), (try? file.read(into: buffer)) != nil,
          let wave = buffer.floatChannelData?[0]
    else { return (form, file.fileFormat.sampleRate, Int(file.fileFormat.channelCount), 0, 0, 0) }
    let frames = Int(buffer.frameLength)
    // The very start and end are left out: an MP3 comes up and dies away over a few thousandths of a second.
    let from = frames / 10, to = frames - frames / 10
    var squares = 0.0, crossings = 0
    for index in from..<to {
        squares += Double(wave[index] * wave[index])
        if index > from, (wave[index - 1] < 0) != (wave[index] < 0) { crossings += 1 }
    }
    let rate = file.processingFormat.sampleRate
    return (
        form, file.fileFormat.sampleRate, Int(file.fileFormat.channelCount), (squares / Double(max(to - from, 1))).squareRoot(),
        Double(crossings) / 2 / (Double(to - from) / rate), Double(frames) / rate
    )
}

func checkCodecs() {
    section("WebP and MP3")
    let convert = ConvertImages(), compress = CompressImages(), sound = ConvertAudio()
    func offers(_ options: [Option], _ value: String) -> Bool {
        options.contains { option in
            if option.key == "format", case .pick(let choices) = option.kind { return choices.contains { $0.0 == value } }
            return false
        }
    }
    print("     the library for WebP is \(WebP.available ? "here" : "not here"), the one for MP3 is \(MP3File.available ? "here" : "not here")")
    check(offers(convert.options, "webp") == WebP.available && offers(compress.options, "webp") == WebP.available && ImageKinds.writable.contains(.webP) == WebP.available,
          "WebP is offered by Convert Images and Compress Images exactly when it can be written")
    check(offers(sound.options, "mp3") == MP3File.available && offers(ExtractAudio().options, "mp3") == MP3File.available,
          "MP3 is offered by Convert Audio and Extract Audio exactly when it can be written")
    if !WebP.available || !MP3File.available {
        print("     NOT CHECKED: writing \(WebP.available ? "" : "WebP ")\(MP3File.available ? "" : "MP3"). Build the libraries first: Vendor/build.sh build/codecs")
    }
    if WebP.available { checkWebP() }
    if MP3File.available { checkMP3() }
}

private func checkWebP() {
    let convert = ConvertImages()
    let photo = Fixture.photo("webp-photo.png", kind: .png), before = try? Data(contentsOf: photo)

    let made = run(convert, [photo], ["format": "webp", "quality": "85"]).first
    let size = made?.file.flatMap { Picture.size($0) }
    print("     a 1600 × 1200 picture: PNG \(Bytes.text(photo.bytes)), WebP \(Bytes.text(made?.file?.bytes ?? 0)), \(String(format: "%.1f", apart(photo, made?.file))) apart")
    check(made?.failed == false && made?.file?.pathExtension == "webp" && kind(made?.file) == "org.webmproject.webp", "Convert Images saves a WebP, and macOS reads it as one")
    check(size?.width == 1600 && size?.height == 1200 && apart(photo, made?.file) < 5, "it is the same size and looks the same")
    check((made?.file?.bytes ?? .max) < photo.bytes / 3, "and is far smaller than the PNG it came from")

    let fine = run(convert, [photo], ["format": "webp", "quality": "95"]).first?.file, rough = run(convert, [photo], ["format": "webp", "quality": "20"]).first?.file
    check((rough?.bytes ?? 0) > 0 && (rough?.bytes ?? .max) * 2 < (fine?.bytes ?? 0) && apart(photo, fine) < apart(photo, rough),
          "lower quality makes a smaller file that is further from the original")

    let clear = Fixture.photo("webp-clear.png", width: 400, height: 300, kind: .png, alpha: true)
    let kept = pixels(run(convert, [clear], ["format": "webp"]).first?.file), was = pixels(clear)
    let corner = 3, middle = (150 * 400 + 200) * 4 + 3
    check(kept?.bytes[corner] == 0 && kept?.bytes[middle] == 255 && was?.bytes[corner] == 0, "the parts of a picture that can be seen through stay so")

    let squeezed = run(CompressImages(), [photo], ["format": "webp", "side": "1280"]).first
    let small = squeezed?.file.flatMap { Picture.size($0) }
    check(kind(squeezed?.file) == "org.webmproject.webp" && small?.width == 1280 && small?.height == 960 && (squeezed?.file?.bytes ?? .max) < photo.bytes / 4,
          "Compress Images saves as WebP too, at the size asked for")

    // A WebP that goes in comes out a WebP.
    if let webp = made?.file {
        let resized = run(ResizeImages(), [webp], ["width": "800"]).first, again = resized?.file.flatMap { Picture.size($0) }
        print("     a WebP resized: \(resized?.note ?? "") \(resized?.file?.lastPathComponent ?? "nothing") \(again.map { "\($0.width) × \($0.height)" } ?? "")")
        check(kind(resized?.file) == "org.webmproject.webp" && (again?.width ?? 1600) < 1600, "a WebP that is resized stays a WebP")
        let stripped = run(RemoveMetadata(), [webp]).first
        check(stripped?.failed == false && kind(stripped?.file) == "org.webmproject.webp", "and so does one that has its details removed")
    }

    // Too large for the kind.
    let long = CGContext(data: nil, width: 16384, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
    var refusal = ""
    do { _ = try WebP.data(long!, quality: 0.8) } catch { refusal = error.localizedDescription }
    check(refusal.contains("16,383"), "a picture too large for WebP is refused in plain words: \(refusal)")

    let many = (0..<12).map { Fixture.photo("webp-many-\($0).jpg", width: 500 + $0 * 20, height: 400) }
    let together = run(convert, many, ["format": "webp"])
    let alone = many.map { run(convert, [$0], ["format": "webp"]).first }
    check(together.count == 12 && zip(together, alone).allSatisfy { pair in
        pair.0.file.flatMap { try? Data(contentsOf: $0) } == pair.1?.file.flatMap { try? Data(contentsOf: $0) } && pair.0.file != nil
    }, "a dozen at once come out byte for byte as each does alone")
    check(before != nil && (try? Data(contentsOf: photo)) == before, "the original is unchanged")
    checkWebPDetails()
}

/// The pieces a WebP file is made of, in order: each one's name and what is in it. Nil if the file is
/// not laid out as a WebP should be, or says it is a different length than it is.
private func pieces(_ url: URL?) -> [(name: String, body: [UInt8])]? {
    guard let url, let data = try? Data(contentsOf: url) else { return nil }
    let file = [UInt8](data)
    guard file.count > 12, String(bytes: file[0..<4], encoding: .ascii) == "RIFF", String(bytes: file[8..<12], encoding: .ascii) == "WEBP" else { return nil }
    func four(_ at: Int) -> Int { Int(file[at]) | Int(file[at + 1]) << 8 | Int(file[at + 2]) << 16 | Int(file[at + 3]) << 24 }
    guard four(4) == file.count - 8 else { return nil }
    var found: [(String, [UInt8])] = []
    var at = 12
    while at + 8 <= file.count {
        let size = four(at + 4)
        guard at + 8 + size <= file.count else { return nil }
        found.append((String(bytes: file[at..<(at + 4)], encoding: .ascii) ?? "?", Array(file[(at + 8)..<(at + 8 + size)])))
        at += 8 + size + (size & 1)
    }
    return at == file.count ? found : nil
}

/// What a picture file says about itself: the groups of details macOS reads from it.
private func said(_ url: URL?) -> [CFString: Any] {
    guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return [:] }
    return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
}

/// What a program that comes with libwebp's own tools says about a file, if this Mac happens to have
/// it. Only ever asked to read.
private func outsider(_ name: String, _ words: [String]) -> String? {
    let path = "/opt/homebrew/bin/" + name
    guard FileManager.default.isExecutableFile(atPath: path) else { return nil }
    let run = Process(), pipe = Pipe()
    run.executableURL = URL(fileURLWithPath: path)
    run.arguments = words
    run.standardOutput = pipe
    run.standardError = pipe
    guard (try? run.run()) != nil else { return nil }
    let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    run.waitUntilExit()
    return text
}

private func checkWebPDetails() {
    let convert = ConvertImages()

    // The camera's details go into the WebP.
    let camera = Fixture.photo("webp-camera.jpg", gps: true)
    let made = run(convert, [camera], ["format": "webp"]).first?.file
    let facts = said(made), parts = pieces(made) ?? []
    let maker = facts[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:], shot = facts[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
    let spot = facts[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]
    print("     a WebP made from a camera's JPEG is made of: \(parts.map { "\($0.name.trimmingCharacters(in: .whitespaces)) \($0.body.count)" }.joined(separator: ", "))")
    print("     and says: made by \(maker[kCGImagePropertyTIFFMake] ?? "nobody") \(maker[kCGImagePropertyTIFFModel] ?? ""), taken \(shot[kCGImagePropertyExifDateTimeOriginal] ?? "never"), at \(spot[kCGImagePropertyGPSLatitude] ?? "nowhere") \(spot[kCGImagePropertyGPSLatitudeRef] ?? "")")
    check(maker[kCGImagePropertyTIFFMake] as? String == "Dotbelt" && maker[kCGImagePropertyTIFFModel] as? String == "Check Camera"
        && shot[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:01:02 03:04:05", "a WebP keeps the camera and the date")
    check(abs((spot[kCGImagePropertyGPSLatitude] as? Double ?? 0) - 51.5007) < 0.001 && spot[kCGImagePropertyGPSLongitudeRef] as? String == "W",
          "and where the picture was taken")
    let flags = parts.first?.body.first ?? 0, canvas = parts.first?.body ?? []
    check(parts.first?.name == "VP8X" && parts.map(\.name).contains("EXIF") && parts.last?.name == "EXIF" && flags & 0x08 != 0 && flags & 0x10 == 0
        && canvas.count == 10 && Int(canvas[4]) | Int(canvas[5]) << 8 == 1599 && Int(canvas[7]) | Int(canvas[8]) << 8 == 1199,
          "the file is laid out as the fuller kind of WebP: its size and what it holds first, the details last")
    check((shot[kCGImagePropertyExifPixelXDimension] as? Int ?? 1600) == 1600 && (shot[kCGImagePropertyExifPixelYDimension] as? Int ?? 1200) == 1200
        && Picture.size(made!)?.width == 1600, "the size written in the details is the picture's own")
    if let report = outsider("webpmux", ["-info", made?.path ?? ""]) {
        print("     libwebp's own webpmux says: \(report.split(separator: "\n").joined(separator: " | "))")
        check(report.contains("EXIF") && report.contains("1600 x 1200") && !report.lowercased().contains("error"), "libwebp's own program reads the file and finds the details")
    } else {
        print("     NOT CHECKED: no second opinion, as webpmux is not on this Mac")
    }

    // A photo taken with the camera on its side is turned upright, and says so.
    let side = Fixture.photo("webp-side.jpg", gps: true, turn: 6)
    let upright = run(convert, [side], ["format": "webp"]).first?.file, turned = said(upright)
    check(pixels(upright).map { $0.width == 1200 && $0.height == 1600 } == true && (turned[kCGImagePropertyOrientation] as? Int ?? 1) == 1,
          "a photo taken on its side comes out upright, and does not ask to be turned again")

    // A plain picture with nothing to say stays the simplest kind of file.
    let plain = Fixture.photo("webp-plain.png", width: 600, height: 400, kind: .png)
    let simple = pieces(run(convert, [plain], ["format": "webp"]).first?.file) ?? []
    check(simple.count == 1 && simple[0].name == "VP8 ", "a picture with no details stays the simple kind of WebP, with nothing added")

    // Lossless.
    let exact = run(convert, [plain], ["format": "webp", "lossless": "yes"]).first?.file
    let lossy = run(convert, [plain], ["format": "webp", "quality": "100"]).first?.file
    print("     600 × 400: PNG \(Bytes.text(plain.bytes)), lossless WebP \(Bytes.text(exact?.bytes ?? 0)), WebP at 100% \(Bytes.text(lossy?.bytes ?? 0)); lossless is \(apart(plain, exact)) apart, 100% is \(String(format: "%.2f", apart(plain, lossy)))")
    check(kind(exact) == "org.webmproject.webp" && pixels(exact)?.bytes == pixels(plain)?.bytes && pixels(plain) != nil, "a lossless WebP has every pixel exactly as it was")
    check(apart(plain, lossy) > 0 && (pieces(exact) ?? []).map(\.name) == ["VP8L"] && (exact?.bytes ?? .max) < plain.bytes,
          "it is the lossless kind of WebP, which the ordinary kind at 100% is not, and is smaller than the PNG")
    let clear = Fixture.photo("webp-clear-exact.png", width: 400, height: 300, kind: .png, alpha: true)
    let clearExact = run(convert, [clear], ["format": "webp", "lossless": "yes"]).first?.file
    let before = pixels(clear), after = pixels(clearExact)
    // Where nothing shows there is no colour to compare, so only how solid each pixel is counts there.
    let same = before != nil && after != nil && (0..<(before!.bytes.count / 4)).allSatisfy { index in
        let at = index * 4
        return before!.bytes[at + 3] == after!.bytes[at + 3] && (before!.bytes[at + 3] == 0 || Array(before!.bytes[at..<(at + 3)]) == Array(after!.bytes[at..<(at + 3)]))
    }
    check(same && before!.bytes[3] == 0, "a see-through picture saved lossless keeps its pixels and what shows through")
    let hidden = ConvertImages().options.first { $0.key == "lossless" }, slider = ConvertImages().options.first { $0.key == "quality" }
    check(hidden?.when?(Settings(["format": "webp"])) == true && hidden?.when?(Settings(["format": "jpeg"])) == false
        && slider?.when?(Settings(["format": "webp", "lossless": "yes"])) == false && slider?.when?(Settings(["format": "webp", "lossless": "no"])) == true,
          "Lossless is offered only for WebP, and puts the quality slider away")
    let both = run(convert, [camera], ["format": "webp", "lossless": "yes"]).first?.file
    check((pieces(both) ?? []).map(\.name) == ["VP8X", "VP8L", "EXIF"] && (said(both)[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFMake] as? String == "Dotbelt",
          "a lossless WebP keeps the camera's details too")

    // Colours wider than an everyday screen's.
    let wide = Fixture.folder.appendingPathComponent("webp-wide.png")
    let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
    let board = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: p3, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    board.setFillColor(CGColor(colorSpace: p3, components: [1, 0, 0, 1])!)
    board.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    let target = CGImageDestinationCreateWithURL(wide as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(target, board.makeImage()!, nil)
    CGImageDestinationFinalize(target)
    let vivid = run(convert, [wide], ["format": "webp", "lossless": "yes"]).first?.file
    func red(_ url: URL?) -> (name: String, values: [UInt8])? {
        guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        var bytes = [UInt8](repeating: 0, count: 4)
        let dot = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: p3, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        dot.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return ((image.colorSpace?.name as String?) ?? "unnamed", Array(bytes.prefix(3)))
    }
    let was = red(wide), now = red(vivid)
    print("     the reddest red of a wide-colour picture: \(was?.values ?? []) in \(was?.name ?? "?"), and as a WebP \(now?.values ?? []) in \(now?.name ?? "?")")
    check((pieces(vivid) ?? []).map(\.name) == ["VP8X", "ICCP", "VP8L"] && now?.values == [255, 0, 0] && was?.values == [255, 0, 0],
          "a picture in wider colours keeps them: the WebP carries the note of its colours, and its reddest red is still that red")
    let washed = red(run(convert, [plain], ["format": "webp", "lossless": "yes"]).first?.file)
    check(washed != nil && !(pieces(run(convert, [plain], ["format": "webp"]).first?.file) ?? []).map(\.name).contains("ICCP"), "a picture in everyday colours carries no such note")

    // The other tools that save WebP.
    let squeezed = run(CompressImages(), [camera], ["format": "webp"]).first?.file
    check((said(squeezed)[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String == "Check Camera"
        && (said(squeezed)[kCGImagePropertyGPSDictionary] as? [CFString: Any]) != nil, "Compress Images keeps the details in a WebP too")
    if let made {
        let smaller = run(ResizeImages(), [made], ["width": "800"]).first?.file, told = said(smaller)
        let inner = told[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        check((told[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFMake] as? String == "Dotbelt"
            && (inner[kCGImagePropertyExifPixelXDimension] as? Int ?? 800) == 800, "a WebP with details that is resized keeps them, and its new size is the one written down")
        let bare = run(RemoveMetadata(), [made]).first?.file
        check(bare != nil && said(bare)[kCGImagePropertyGPSDictionary] == nil && (said(bare)[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFMake] == nil
            && !(pieces(bare) ?? [("EXIF", [])]).map(\.name).contains("EXIF"), "Remove Metadata takes everything out of a WebP")
        let placeless = run(RemoveMetadata(), [made], ["what": "place"]).first?.file
        check(placeless != nil && said(placeless)[kCGImagePropertyGPSDictionary] == nil
            && (said(placeless)[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String == "Check Camera",
              "or only where it was taken, leaving the camera")
    }
}

/// A sound file with details in it: an M4A made here, saved again with a title, an artist, a cover
/// picture and the rest, in the way Music and other apps keep them.
private func tagged(_ name: String, title: String, artist: String, cover: Data?) -> URL {
    let plain = Fixture.audio("plain-" + name, seconds: 2, pitch: 520)
    let url = Fixture.folder.appendingPathComponent(name)
    try? FileManager.default.removeItem(at: url)
    func item(_ id: AVMetadataIdentifier, _ value: NSCopying & NSObjectProtocol, kind: CFString? = nil) -> AVMetadataItem {
        let made = AVMutableMetadataItem()
        made.identifier = id
        made.value = value
        if let kind { made.dataType = kind as String }
        return made
    }
    var details = [
        item(.iTunesMetadataSongName, title as NSString), item(.iTunesMetadataArtist, artist as NSString),
        item(.iTunesMetadataAlbum, "Harbour Lights" as NSString), item(.iTunesMetadataAlbumArtist, "The Check Players" as NSString),
        item(.iTunesMetadataComposer, "A. Tester" as NSString), item(.iTunesMetadataUserGenre, "Sea Shanty" as NSString),
        item(.iTunesMetadataReleaseDate, "2019-03-01" as NSString), item(.iTunesMetadataUserComment, "Made for the checks." as NSString),
        item(.iTunesMetadataLyrics, "First line\nSecond line" as NSString),
        item(.iTunesMetadataTrackNumber, Data([0, 0, 0, 3, 0, 12, 0, 0]) as NSData), item(.iTunesMetadataDiscNumber, Data([0, 0, 0, 1, 0, 2]) as NSData),
    ]
    if let cover { details.append(item(.iTunesMetadataCoverArt, cover as NSData, kind: kCMMetadataBaseDataType_JPEG)) }
    guard let session = AVAssetExportSession(asset: AVURLAsset(url: plain), presetName: AVAssetExportPresetPassthrough) else { return plain }
    session.outputURL = url
    session.outputFileType = .m4a
    session.metadata = details
    let done = DispatchSemaphore(value: 0)
    session.exportAsynchronously { done.signal() }
    done.wait()
    if session.status != .completed { print("     could not make \(name): \(session.error?.localizedDescription ?? "no reason given")") }
    return url
}

/// The details in a sound file, as Dotbelt reads them.
private func details(_ url: URL?) -> SongDetails {
    guard let url else { return SongDetails() }
    return (try? Wait.on { await SongDetails.read(AVURLAsset(url: url)) }) ?? SongDetails()
}

/// The note an MP3 opens with, read by hand: each piece's name and what is in it, and how many bytes
/// the whole note takes. Nil when the file does not open with one.
private func opening(_ url: URL?) -> (pieces: [(name: String, body: [UInt8])], length: Int)? {
    guard let url, let data = try? Data(contentsOf: url) else { return nil }
    let file = [UInt8](data)
    guard file.count > 10, file[0] == 0x49, file[1] == 0x44, file[2] == 0x33, file[3] == 3 else { return nil }
    let size = Int(file[6]) << 21 | Int(file[7]) << 14 | Int(file[8]) << 7 | Int(file[9])
    guard file[6...9].allSatisfy({ $0 < 0x80 }), 10 + size <= file.count else { return nil }
    var found: [(String, [UInt8])] = []
    var at = 10
    while at + 10 <= 10 + size {
        let length = Int(file[at + 4]) << 24 | Int(file[at + 5]) << 16 | Int(file[at + 6]) << 8 | Int(file[at + 7])
        guard at + 10 + length <= 10 + size, let name = String(bytes: file[at..<(at + 4)], encoding: .ascii) else { return nil }
        found.append((name, Array(file[(at + 10)..<(at + 10 + length)])))
        at += 10 + length
    }
    return at == 10 + size ? (found, 10 + size) : nil
}

/// What the older sound library in macOS reads from a file: a list of names and values.
private func older(_ url: URL?) -> [String: String] {
    var file: AudioFileID?
    guard let url, AudioFileOpenURL(url as CFURL, .readPermission, 0, &file) == noErr, let file else { return [:] }
    defer { AudioFileClose(file) }
    var size = UInt32(MemoryLayout<Unmanaged<CFDictionary>?>.size)
    var info: Unmanaged<CFDictionary>?
    guard AudioFileGetProperty(file, kAudioFilePropertyInfoDictionary, &size, &info) == noErr, let found = info?.takeRetainedValue() as? [String: Any] else { return [:] }
    return found.mapValues { "\($0)" }
}

/// A copy of a FLAC file with a block of comments written into it by hand, as FLAC lays them out.
private func labelFLAC(_ plain: URL, as name: String, _ lines: [String]) -> URL? {
    guard let data = try? Data(contentsOf: plain) else { return nil }
    let file = [UInt8](data)
    guard file.count > 8, String(bytes: file[0..<4], encoding: .ascii) == "fLaC" else { return nil }
    var at = 4, blocks: [(kind: UInt8, body: [UInt8])] = []
    while at + 4 <= file.count {
        let head = file[at], length = Int(file[at + 1]) << 16 | Int(file[at + 2]) << 8 | Int(file[at + 3])
        guard at + 4 + length <= file.count else { return nil }
        blocks.append((head & 0x7F, Array(file[(at + 4)..<(at + 4 + length)])))
        at += 4 + length
        if head & 0x80 != 0 { break }
    }
    func four(_ value: Int) -> [UInt8] { (0..<4).map { UInt8((value >> ($0 * 8)) & 0xFF) } }
    let vendor = Array("Dotbelt".utf8)
    var comments = four(vendor.count) + vendor + four(lines.count)
    for line in lines { comments += four(line.utf8.count) + Array(line.utf8) }
    blocks.removeAll { $0.kind == 4 }
    guard !blocks.isEmpty else { return nil }
    blocks.insert((4, comments), at: 1)
    var out = Array("fLaC".utf8)
    for (index, block) in blocks.enumerated() {
        let size = block.body.count
        out += [block.kind | (index == blocks.count - 1 ? 0x80 : 0), UInt8(size >> 16), UInt8((size >> 8) & 0xFF), UInt8(size & 0xFF)] + block.body
    }
    let url = Fixture.folder.appendingPathComponent(name)
    return (try? Data(out + file[at...]).write(to: url)) != nil ? url : nil
}

private func checkMP3Details() {
    let convert = ConvertAudio()
    let picture = try? Data(contentsOf: Fixture.photo("mp3-cover.jpg", width: 300, height: 300))
    let song = tagged("mp3-song.m4a", title: "Low Tide", artist: "Mara Quill", cover: picture)
    let had = details(song)
    print("     the M4A says: \(had.title ?? "-") by \(had.artist ?? "-"), on \(had.album ?? "-") (\(had.albumArtist ?? "-")), \(had.genre ?? "-"), \(had.year ?? "-"), track \(had.track ?? "-"), disc \(had.disc ?? "-"), cover \(had.cover?.count ?? 0) bytes")
    check(had.title == "Low Tide" && had.artist == "Mara Quill" && had.album == "Harbour Lights" && had.track == "3/12" && had.disc == "1/2"
        && had.year == "2019" && had.genre == "Sea Shanty" && had.cover == picture && picture != nil, "the details of an M4A are read: title, artist, album, track, year, kind of music and cover")

    let made = run(convert, [song], ["format": "mp3", "bitrate": "192"]).first?.file
    let kept = details(made), note = opening(made)
    print("     its MP3 opens with a note of \(note?.length ?? 0) bytes: \((note?.pieces ?? []).map { "\($0.name) \($0.body.count)" }.joined(separator: ", "))")
    check(kept == had && !kept.isEmpty, "an MP3 made from it says everything the M4A said, cover and all")
    let names = (note?.pieces ?? []).map(\.name)
    check(names == ["TIT2", "TPE1", "TALB", "TPE2", "TCOM", "TCON", "TYER", "TRCK", "TPOS", "COMM", "USLT", "APIC"]
        && note?.pieces.first.map { $0.body == [0] + Array("Low Tide".utf8) } == true
        && note?.pieces.last.map { Array($0.body.suffix(picture?.count ?? 1)) == [UInt8](picture ?? Data()) && $0.body.starts(with: [0] + Array("image/jpeg".utf8) + [0, 3, 0]) } == true,
          "read by hand, the note holds each detail in its own piece, the title in plain letters and the cover byte for byte")
    // The sound starts straight after the note, with the piece that says how long it plays.
    if let made, let note, let bytes = try? Data(contentsOf: made) {
        let file = [UInt8](bytes), first = Array(file[note.length..<min(note.length + 200, file.count)])
        let label = String(decoding: first, as: UTF8.self)
        check(first.count > 4 && first[0] == 0xFF && first[1] & 0xE0 == 0xE0 && (label.contains("Info") || label.contains("Xing")) && abs(playingTime(made) - 2) < 0.06,
              "the sound begins straight after the note, and the file still says truly how long it plays: \(String(format: "%.3f", playingTime(made))) s")
        let sound = heard(made)
        check(sound.form == kAudioFormatMPEGLayer3 && abs(sound.pitch - 520) < 5 && sound.level > 0.2, "and plays the same note as before")
    } else {
        check(false, "the MP3 opens with a note of its details")
    }
    // A second opinion: the older part of macOS that reads sound files, which is not the part Dotbelt asks.
    let second = older(made)
    print("     the system's other reader says: \(second.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", "))")
    check(second["title"] == "Low Tide" && second["artist"] == "Mara Quill" && second["album"] == "Harbour Lights" && second["genre"] == "Sea Shanty"
        && (second["track number"] ?? "").hasPrefix("3") && (second["year"] ?? second["recorded date"] ?? "").hasPrefix("2019"),
          "a different reader, the one in macOS's older sound library, finds the same title, artist, album, track and year")

    // Letters beyond the plain ones.
    let far = tagged("mp3-far.m4a", title: "Señorita 夜曲 🎷", artist: "Zoë Ångström", cover: nil)
    let farMade = run(convert, [far], ["format": "mp3"]).first?.file, farKept = details(farMade)
    check(farKept.title == "Señorita 夜曲 🎷" && farKept.artist == "Zoë Ångström" && farKept == details(far) && farKept.cover == nil,
          "accents, Chinese and an emoji in the details come through whole")
    check(older(farMade)["title"] == "Señorita 夜曲 🎷" && older(farMade)["artist"] == "Zoë Ångström", "and the other reader reads them the same")

    // From a FLAC, which keeps its details in yet another way.
    let lossless = run(convert, [Fixture.audio("mp3-flac-src.wav", seconds: 2, pitch: 300)], ["format": "flac"]).first?.file
    if let lossless, let labelled = labelFLAC(lossless, as: "mp3-labelled.flac", [
        "TITLE=Low Tide", "ARTIST=Mara Quill", "ALBUM=Harbour Lights", "TRACKNUMBER=3", "TRACKTOTAL=12", "DISCNUMBER=1", "DATE=2019-03-01",
        "GENRE=Sea Shanty", "ALBUMARTIST=The Check Players", "COMPOSER=A. Tester",
    ]) {
        let fromFLAC = details(run(convert, [labelled], ["format": "mp3"]).first?.file)
        print("     a FLAC's MP3 says: \(fromFLAC.title ?? "-") by \(fromFLAC.artist ?? "-"), \(fromFLAC.album ?? "-"), track \(fromFLAC.track ?? "-"), disc \(fromFLAC.disc ?? "-"), \(fromFLAC.year ?? "-"), \(fromFLAC.genre ?? "-")")
        check(fromFLAC.title == "Low Tide" && fromFLAC.artist == "Mara Quill" && fromFLAC.album == "Harbour Lights" && fromFLAC.track == "3/12" && fromFLAC.disc == "1"
            && fromFLAC.year == "2019" && fromFLAC.genre == "Sea Shanty" && fromFLAC.albumArtist == "The Check Players" && fromFLAC.composer == "A. Tester",
              "a FLAC's details go into its MP3")
        let asM4A = details(run(convert, [labelled], ["format": "m4a"]).first?.file)
        check(asM4A.title == "Low Tide" && asM4A.artist == "Mara Quill" && asM4A.track == "3/12" && asM4A.genre == "Sea Shanty" && asM4A.year == "2019", "and into its M4A")
    } else {
        check(false, "a FLAC could be made and labelled for the checks")
    }

    // The other ways an MP3 is made.
    if let made {
        let cut = run(TrimAudio(), [made], ["from": "0.5", "to": "1.5"]).first?.file, cutKept = details(cut)
        check(cut?.pathExtension == "mp3" && cutKept == had && abs(playingTime(cut ?? made) - 1) < 0.06, "an MP3 that is trimmed keeps its details")
        let again = run(convert, [made], ["format": "mp3", "bitrate": "128"]).first?.file
        check(details(again) == had && opening(again)?.pieces.count == 12, "and so does one saved again at another bitrate, with no detail written twice")
        let back = run(convert, [made], ["format": "m4a"]).first?.file, backKept = details(back)
        check(backKept.title == "Low Tide" && backKept.artist == "Mara Quill" && backKept.cover != nil, "an MP3 made here turned back into an M4A still has its title, artist and cover")
    }
    let film = Fixture.folder.appendingPathComponent("mp3-titled.mp4")
    try? FileManager.default.removeItem(at: film)
    if let session = AVAssetExportSession(asset: AVURLAsset(url: Fixture.video("mp3-untitled.mp4", seconds: 2)), presetName: AVAssetExportPresetPassthrough) {
        let name = AVMutableMetadataItem()
        name.identifier = .commonIdentifierTitle
        name.value = "Holiday Film" as NSString
        session.outputURL = film
        session.outputFileType = .mp4
        session.metadata = [name]
        let done = DispatchSemaphore(value: 0)
        session.exportAsynchronously { done.signal() }
        done.wait()
    }
    let lifted = run(ExtractAudio(), [film], ["format": "mp3"]).first?.file
    check(details(lifted).title == "Holiday Film", "the sound taken from a video as an MP3 keeps the video's title")

    // Nothing to say.
    let bare = run(convert, [Fixture.audio("mp3-bare.wav", seconds: 1)], ["format": "mp3"]).first?.file
    check(opening(bare) == nil && details(bare).isEmpty && (try? Data(contentsOf: bare ?? song))?.first == 0xFF, "a sound with no details gets no note at all, and starts with the sound")
    check(SongDetails().tag.isEmpty && SongDetails(title: "x").tag.count == 10 + 10 + 2, "the note for one short title is 22 bytes, and for nothing, none")
}

private func checkMP3() {
    let convert = ConvertAudio()
    let tone = Fixture.audio("mp3-tone.wav", seconds: 3, pitch: 440), before = try? Data(contentsOf: tone)

    let made = run(convert, [tone], ["format": "mp3", "bitrate": "192"]).first
    let got = heard(made?.file)
    let start = (try? Data(contentsOf: made?.file ?? tone))?.prefix(2).map { $0 } ?? []
    print("     3 seconds of a 440 Hz tone at 192 kbps: \(Bytes.text(made?.file?.bytes ?? 0)), plays \(String(format: "%.3f", playingTime(made?.file ?? tone))) s, heard at \(Int(got.pitch)) Hz, level \(String(format: "%.2f", got.level))")
    check(made?.failed == false && made?.file?.pathExtension == "mp3" && got.form == kAudioFormatMPEGLayer3 && start.first == 0xFF && (start.last ?? 0) & 0xE0 == 0xE0,
          "Convert Audio saves an MP3, and macOS reads it as one")
    check(abs(playingTime(made?.file ?? tone) - 3) < 0.06 && got.rate == 44100 && got.channels == 2, "it plays for as long, at the same rate, in stereo")
    check(abs(got.pitch - 440) < 4 && got.level > 0.2 && got.level < 0.35, "and holds the same note at the same loudness")
    check(abs(Double(made?.file?.bytes ?? 0) - 192_000 / 8 * 3) < 6000, "192 kbps for 3 seconds comes to about 72 KB")

    let low = run(convert, [tone], ["format": "mp3", "bitrate": "96"]).first?.file, high = run(convert, [tone], ["format": "mp3", "bitrate": "320"]).first?.file
    check((low?.bytes ?? 0) > 0 && abs(Double(high?.bytes ?? 0) / Double(max(low?.bytes ?? 1, 1)) - 320.0 / 96) < 0.2, "the bitrate chosen sets the size: 320 kbps is \(String(format: "%.2f", Double(high?.bytes ?? 0) / Double(max(low?.bytes ?? 1, 1)))) times 96")

    // From other kinds, and back again.
    let aac = Fixture.audio("mp3-from.m4a", seconds: 2, pitch: 660)
    let fromAAC = heard(run(convert, [aac], ["format": "mp3"]).first?.file)
    check(fromAAC.form == kAudioFormatMPEGLayer3 && abs(fromAAC.pitch - 660) < 6, "an M4A becomes an MP3 with the same note")
    let back = made?.file.flatMap { run(convert, [$0], ["format": "wav"]).first?.file }
    check(abs(heard(back).pitch - 440) < 4 && abs(playingTime(back ?? tone) - 3) < 0.06, "an MP3 made here converts back to WAV, still 3 seconds of the same note")

    // The other tools that can now write it.
    let film = Fixture.video("mp3-film.mp4", seconds: 2)
    let lifted = run(ExtractAudio(), [film], ["format": "mp3"]).first, liftedSound = heard(lifted?.file)
    check(lifted?.file?.pathExtension == "mp3" && liftedSound.form == kAudioFormatMPEGLayer3 && abs(playingTime(lifted?.file ?? film) - 2) < 0.08 && liftedSound.level > 0.05,
          "Extract Audio saves a video's sound as an MP3")
    if let mp3 = made?.file {
        let cut = run(TrimAudio(), [mp3], ["from": "1", "to": "2.5"]).first
        print("     an MP3 trimmed from 1 to 2.5: \(cut?.file?.lastPathComponent ?? "nothing"), \(cut?.note ?? ""), plays \(String(format: "%.3f", playingTime(cut?.file ?? mp3))) s")
        check(cut?.file?.pathExtension == "mp3" && heard(cut?.file).form == kAudioFormatMPEGLayer3 && abs(playingTime(cut?.file ?? mp3) - 1.5) < 0.06,
              "Trim Audio now keeps an MP3 an MP3")
    }

    let many = (0..<12).map { Fixture.audio("mp3-many-\($0).wav", seconds: 1, pitch: 300 + Double($0) * 40) }
    let together = run(convert, many, ["format": "mp3"]), alone = many.map { run(convert, [$0], ["format": "mp3"]).first }
    check(together.count == 12 && zip(together, alone).allSatisfy { pair in
        pair.0.file.flatMap { try? Data(contentsOf: $0) } == pair.1?.file.flatMap { try? Data(contentsOf: $0) } && pair.0.file != nil
    }, "a dozen at once come out byte for byte as each does alone")
    check(run(convert, [Fixture.text("mp3-not.wav", "not sound")], ["format": "mp3"]).first?.failed == true, "a file that is not sound fails plainly")
    check(before != nil && (try? Data(contentsOf: tone)) == before, "the original is unchanged")
    checkMP3Details()
}
