// Checks for the two kinds of file macOS cannot write and Dotkit can: WebP, written by libwebp, and
// MP3, written by LAME. Both come as libraries built from the sources in Vendor. When they have not
// been built, the checks say so, and check instead that the tools do not offer what they cannot do.
//
//   Vendor/build.sh build/codecs
//   swiftc -O -j16 -D ONLY_CODECS Dotkit/Core/Kit/*.swift Dotkit/Core/Images/*.swift Dotkit/Core/Media/*.swift \
//     Tools/check/Support.swift Tools/check/CodecsChecks.swift Tools/check/main.swift -o /tmp/dotkit-check-codecs

import AVFoundation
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
}
