// Checks for the Mac shelf's file tools.

import AppKit
import ImageIO
import UniformTypeIdentifiers

func checkMac() {
    section("Mac")
    checkShelf(MacShelf.tools, .mac)
    checkAppIcons()
}

private func checkAppIcons() {
    section("App Icons")
    let tool = AppIcons()
    // A made-up app whose icon file holds all ten pictures of a Mac icon, each size in a colour of
    // its own, so that what comes out says which of them it was made from.
    let app = macApp("Made Up", names: "Glyph", sizes: macEvery)
    let own = app.appendingPathComponent("Contents/Resources/Glyph.icns")
    let before = macTree(app)

    // A dropped app is a folder. The app's file list goes by the ending of a name, takes an app for
    // a plain folder and opens it up, so the tool has to be one that takes folders as they are.
    let opened = FileList.gather([app], kinds: [.item]).map { String($0.path.dropFirst(app.path.count + 1)) }
    print("     through the file list, a dropped app comes apart into \(opened)")
    let whole = run(tool, [app])
    check(tool.takesFolders && whole.count == 1 && whole.first?.source == app && whole.first?.failed == false,
          "an app is taken as it is, as one thing: it never goes through the file list, which would open it up")
    check(AppIcons.isApp(app) && !AppIcons.isApp(app.appendingPathComponent("Contents")) && !AppIcons.isApp(app.deletingLastPathComponent()),
          "an app is told from the folders in it and around it")

    // Each size comes from the picture of that size in the app's own icon file.
    for side in AppIcons.sides {
        let made = run(tool, [app], ["size": String(side)]).first
        let size = made?.file.flatMap { Picture.size($0) }, colour = made?.file.flatMap { macPixels($0)?.middle }
        let good = made?.failed == false && made?.file?.lastPathComponent == "Made Up.png" && made?.source == app && made?.note == "\(side) × \(side)"
            && size?.width == side && size?.height == side && macNear(colour, macShade(side))
        if !good { print("     \(side): \(made?.note ?? "no result"), \(size.map { "\($0.width) × \($0.height)" } ?? "no picture"), colour \(colour.map { "\($0)" } ?? "none")") }
        check(good, "\(side): a PNG \(side) pixels square, made from the \(side) pixel picture in the icon file the app names")
    }
    let usual = run(tool, [app]).first?.file.flatMap { Picture.size($0) }
    check(usual?.width == 1024 && run(tool, [app], ["size": "300"]).first?.note == "1024 × 1024", "the usual size is 1024, and a size that is not offered gives that too")
    let picks: [[String]] = tool.options.map { if case .pick(let all) = $0.kind { return all.map(\.0) } else { return [] } }
    check(picks == [["png", "icns"], ["1024", "512", "256", "128"]], "the choices are PNG or ICNS, and four sizes")

    // An icon file with gaps: a size that is missing is made from the next larger picture.
    let gaps = macApp("Gaps", names: "Gaps.icns", sizes: [(16, 1), (128, 2), (512, 2)])
    let down = run(tool, [gaps], ["size": "128"]).first, half = run(tool, [gaps], ["size": "512"]).first
    check(down?.file.flatMap { Picture.size($0) }?.width == 128 && macNear(down?.file.flatMap { macPixels($0)?.middle }, macShade(256))
        && half?.file.flatMap { Picture.size($0) }?.width == 512 && macNear(half?.file.flatMap { macPixels($0)?.middle }, macShade(1024)),
        "a size the icon file lacks is made from the next larger one in it, and the name may be given with its ending")

    // ICNS: an icon file that goes up to full size is the app's own, and is copied as it is.
    let copied = run(tool, [app], ["format": "icns"]).first
    check(copied?.failed == false && copied?.file?.lastPathComponent == "Made Up.icns" && copied?.note == "10 sizes, up to 1024 × 1024"
        && copied?.file.flatMap { try? Data(contentsOf: $0) } == (try? Data(contentsOf: own)), "as ICNS, a full icon file comes out byte for byte")
    check(tool.options[1].when?(Settings(["format": "icns"])) == false && tool.options[1].when?(Settings(["format": "png"])) == true, "the size is only asked for when a PNG is wanted")

    // Apps that keep only a small icon file, or none: the Finder's icon is used instead.
    let small = macApp("Small", names: "Small", sizes: [(16, 1), (32, 1), (128, 1), (128, 2)])
    let bare = macApp("Bare", names: nil, sizes: [])
    let lost = macApp("Lost", names: "Nowhere", sizes: [])
    let torn = macApp("Torn", names: "Torn", sizes: [])
    try? Data("not an icon".utf8).write(to: torn.appendingPathComponent("Contents/Resources/Torn.icns"))
    let kept = run(tool, [small], ["size": "256"]).first
    check(macNear(kept?.file.flatMap { macPixels($0)?.middle }, macShade(256)), "a small icon file is still used for the sizes it has")
    let grown = run(tool, [small], ["size": "1024"]).first
    let generic = run(tool, [bare], ["size": "1024"]).first
    print("     Small.app at 1024: \(grown?.note ?? ""), \(macInk(grown?.file))% of it drawn on. Bare.app: \(generic?.note ?? ""), \(macInk(generic?.file))% drawn on")
    check(grown?.failed == false && grown?.file.flatMap { Picture.size($0) }?.width == 1024 && macInk(grown?.file) > 20,
          "asked for more than its icon file holds, the Finder's icon is given at full size, not a small one blown up")
    check(generic?.failed == false && generic?.file.flatMap { Picture.size($0) }?.width == 1024 && macInk(generic?.file) > 20, "an app that names no icon gets the Finder's icon for it")
    for (app, what) in [(lost, "an app that names an icon file it does not have"), (torn, "an app whose icon file cannot be read")] {
        let made = run(tool, [app], ["size": "512"]).first
        check(made?.failed == false && made?.file.flatMap { Picture.size($0) }?.width == 512 && macInk(made?.file) > 20, "\(what) gets the Finder's icon too")
    }
    let built = run(tool, [small], ["format": "icns"]).first
    let sizes = built?.file.map { AppIcons.sizes(in: $0).sorted() } ?? []
    print("     an icon file built for Small.app: \(built?.note ?? ""), \(sizes)")
    check(built?.failed == false && sizes == [16, 32, 32, 64, 128, 256, 256, 512, 512, 1024] && built?.note == "10 sizes, up to 1024 × 1024",
          "as ICNS, an app with only a small icon file gets one built with all ten pictures")
    check(built?.file.flatMap { AppIcons.picture(in: $0, side: 1024) }.map { macInk($0) > 20 } == true, "and its largest picture is drawn on")

    // A real app, only ever read. Calculator names an icon file, but it is a small one: the real
    // icon is kept elsewhere.
    let real = URL(fileURLWithPath: "/System/Applications/Calculator.app")
    if let file = AppIcons.iconFile(of: real), let largest = AppIcons.sizes(in: file).max() {
        let stamp = macStamp(real)
        print("     Calculator names \(file.lastPathComponent), which holds \(AppIcons.sizes(in: file).sorted())")
        let fits = run(tool, [real], ["size": String(min(largest, 256))]).first
        let direct = AppIcons.picture(in: file, side: min(largest, 256)).flatMap { macPixels($0) }
        check(fits?.failed == false && direct != nil && fits?.file.flatMap { macPixels($0) }?.all == direct?.all,
              "for a real app, a size its icon file holds comes out pixel for pixel as it is in that file")
        let big = run(tool, [real], ["size": "1024"]).first
        let same = big?.file.flatMap { macPixels($0) }?.all == generic?.file.flatMap { macPixels($0) }?.all
        print("     Calculator at 1024: \(big?.note ?? ""), \(macInk(big?.file))% drawn on, \(same ? "the same as" : "unlike") the icon of an app with none")
        check(big?.failed == false && big?.file?.lastPathComponent == "Calculator.png" && big?.file.flatMap { Picture.size($0) }?.width == 1024 && macInk(big?.file) > 20 && !same,
              largest < 1024
                ? "asked for 1024 where the file stops at \(largest), it gets the Finder's icon: full size, and its own, not the one for apps without"
                : "its icon comes out at 1024")
        check(macStamp(real) == stamp, "and the app itself is untouched")
    } else {
        check(false, "Calculator could be read to try a real app")
    }

    // A dozen at once, then each alone: from the icon files, and from the Finder.
    let dozen = (1...12).map { macApp("Batch \($0)", names: "Icon", sizes: macEvery, tint: $0) }
    let poor = (1...12).map { macApp("Plain \($0)", names: "Icon", sizes: [(16, 1), (32, 1)], tint: $0) }
    for (apps, side, what) in [(dozen, "256", "from their icon files"), (poor, "512", "from the Finder")] {
        let together = run(tool, apps, ["size": side])
        var same = together.count == 12
        for (index, app) in apps.enumerated() where same {
            let alone = run(tool, [app], ["size": side]).first
            let name = app.deletingPathExtension().lastPathComponent + ".png"
            same = together[index].source == app && together[index].file?.lastPathComponent == name && !together[index].failed
                && together[index].file.flatMap { macPixels($0) }?.all == alone?.file.flatMap { macPixels($0) }?.all
            if side == "256" { same = same && macNear(together[index].file.flatMap { macPixels($0)?.middle }, macShade(256, tint: index + 1)) }
        }
        check(same, "a dozen apps at once, \(what): each icon is the same as when its app is done alone")
    }

    // Failures.
    let words = Fixture.text("mac/notes.txt", "words\n"), fake = Fixture.text("mac/Fake.app", "not a folder\n")
    let mixed = run(tool, [words, app, fake, Fixture.folder.appendingPathComponent("mac"), Fixture.folder.appendingPathComponent("mac/Gone.app")])
    check(mixed.count == 5 && mixed[0].failed && mixed[0].note == "notes.txt is not an app." && mixed[2].failed && mixed[2].note == "Fake.app is not an app."
        && mixed[3].note == "mac is not an app." && mixed[4].note == "Gone.app is no longer there.", "a text file, a file named like an app, a plain folder and an app that has gone are each refused in plain words")
    check(!mixed[1].failed && mixed[1].file != nil && mixed.filter { $0.file != nil }.count == 1, "and the app among them is still done")
    check(macTree(app) == before, "the app is unchanged")
}

// MARK: Made-up apps

/// The ten pictures of a Mac icon: five sizes in points, each plain and at twice the detail.
private let macEvery: [(points: Int, detail: Int)] = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]

/// The colour a made-up icon has at one size in pixels. `tint` tells one app's icon from another's.
private func macShade(_ pixels: Int, tint: Int = 0) -> [Int] {
    let reds = [16: 250, 32: 20, 64: 60, 128: 230, 256: 30, 512: 200, 1024: 240], greens = [16: 20, 32: 220, 64: 60, 128: 210, 256: 200, 512: 40, 1024: 130]
    return [reds[pixels] ?? 0, greens[pixels] ?? 0, 10 + tint * 20, 255]
}

/// Makes an app in scratch: a folder laid out as an app is, with a program that is only words, an
/// Info.plist naming its icon file as `names` (nothing if nil), and an icon file of these sizes
/// (none if there are no sizes).
private func macApp(_ name: String, names: String?, sizes: [(points: Int, detail: Int)], tint: Int = 0) -> URL {
    let app = Fixture.folder.appendingPathComponent("mac/\(name).app", isDirectory: true)
    let resources = app.appendingPathComponent("Contents/Resources", isDirectory: true)
    try? FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
    try? Data("only words\n".utf8).write(to: app.appendingPathComponent("Contents/MacOS/\(name)"))
    var about: [String: Any] = ["CFBundleName": name, "CFBundleIdentifier": "check.dotbelt.\(name.replacingOccurrences(of: " ", with: "-"))", "CFBundlePackageType": "APPL"]
    if let names { about["CFBundleIconFile"] = names }
    (about as NSDictionary).write(to: app.appendingPathComponent("Contents/Info.plist"), atomically: true)
    guard !sizes.isEmpty, let names else { return app }
    let file = resources.appendingPathComponent(names.hasSuffix(".icns") ? names : names + ".icns")
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    if let target = CGImageDestinationCreateWithURL(file as CFURL, UTType.icns.identifier as CFString, sizes.count, nil) {
        for (points, detail) in sizes {
            let side = points * detail, shade = macShade(side, tint: tint)
            let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            context.setFillColor(CGColor(srgbRed: CGFloat(shade[0]) / 255, green: CGFloat(shade[1]) / 255, blue: CGFloat(shade[2]) / 255, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            CGImageDestinationAddImage(target, context.makeImage()!, [kCGImagePropertyDPIWidth: 72 * detail, kCGImagePropertyDPIHeight: 72 * detail] as CFDictionary)
        }
        CGImageDestinationFinalize(target)
    }
    return app
}

// MARK: Reading results back

/// Every pixel of a picture as red, green, blue and how solid it is, and the one in the middle.
private func macPixels(_ image: CGImage) -> (all: [UInt8], middle: [Int])? {
    let width = image.width, height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = bytes.withUnsafeMutableBytes { room -> Bool in
        guard let context = CGContext(
            data: room.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
    }
    guard drawn else { return nil }
    let at = ((height / 2) * width + width / 2) * 4
    return (bytes, (0..<4).map { Int(bytes[at + $0]) })
}

private func macPixels(_ file: URL) -> (all: [UInt8], middle: [Int])? {
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
    return macPixels(image)
}

/// Whether a pixel is a colour, give or take a little.
private func macNear(_ pixel: [Int]?, _ shade: [Int]) -> Bool {
    guard let pixel, pixel.count == shade.count else { return false }
    return zip(pixel, shade).allSatisfy { abs($0 - $1) <= 3 }
}

/// How much of a picture has anything drawn on it, out of a hundred.
private func macInk(_ image: CGImage) -> Int {
    guard let pixels = macPixels(image)?.all else { return 0 }
    var drawn = 0
    for index in stride(from: 3, to: pixels.count, by: 4) where pixels[index] > 25 { drawn += 1 }
    return drawn * 100 / max(pixels.count / 4, 1)
}

private func macInk(_ file: URL?) -> Int {
    guard let file, let source = CGImageSourceCreateWithURL(file as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return 0 }
    return macInk(image)
}

/// Every file in an app by its path, with its contents.
private func macTree(_ folder: URL) -> [String: Data] {
    var found: [String: Data] = [:]
    guard let walker = FileManager.default.enumerator(atPath: folder.path) else { return found }
    while let path = walker.nextObject() as? String {
        let url = folder.appendingPathComponent(path)
        found[path] = url.isFolder ? Data("a folder".utf8) : ((try? Data(contentsOf: url)) ?? Data("unreadable".utf8))
    }
    return found
}

/// When an app and the icon file it names were last changed.
private func macStamp(_ app: URL) -> [Date] {
    [app, AppIcons.iconFile(of: app) ?? app].map { ((try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date) ?? .distantPast }
}
