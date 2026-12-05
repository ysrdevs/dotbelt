import Foundation
import Security

/// "1.0.3" as numbers, so that 1.0.10 comes after 1.0.9 and a leading "v" does not matter.
struct AppVersion: Comparable, CustomStringConvertible {
    let parts: [Int]

    init?(_ text: String) {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(pieces.count) else { return nil }
        var parts: [Int] = []
        for piece in pieces {
            guard !piece.isEmpty, piece.count <= 6, piece.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(piece) else { return nil }
            parts.append(number)
        }
        self.parts = parts
    }

    var description: String { parts.map(String.init).joined(separator: ".") }

    static func < (a: AppVersion, b: AppVersion) -> Bool {
        for index in 0..<max(a.parts.count, b.parts.count) {
            let x = index < a.parts.count ? a.parts[index] : 0, y = index < b.parts.count ? b.parts[index] : 0
            if x != y { return x < y }
        }
        return false
    }

    static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }

    /// The version of the copy that is running.
    static let running = AppVersion(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") ?? AppVersion("0")!
}

/// A published version, as GitHub describes it.
struct UpdateRelease: Equatable {
    var version: String
    /// What is new: the release's text up to its Install heading, which only makes sense on the web page.
    var notes: String
    var page: URL
    /// The disk image.
    var image: URL
    var size: Int64?
}

enum UpdateError: LocalizedError, Equatable {
    case unreachable, busy, unreadable, download, tooBig, image, noApp, signature, notNewer(String)

    var errorDescription: String? {
        switch self {
        case .unreachable: return "GitHub could not be reached."
        case .busy: return "GitHub is not answering right now. Try again in a while."
        case .unreadable: return "GitHub's answer could not be read."
        case .download: return "The download did not finish."
        case .tooBig: return "The download is not the size GitHub said it would be."
        case .image: return "The disk image could not be opened."
        case .noApp: return "The disk image does not hold \(Look.name)."
        case .signature: return "The download is not a copy of \(Look.name) signed by its developer and checked by Apple, so it was not installed."
        case .notNewer(let version): return "The download is version \(version), which is not newer than this one."
        }
    }
}

/// Lets a download, or the check of one, be stopped from another thread.
final class UpdateStop: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    private var waiting: [() -> Void] = []

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set() {
        lock.lock()
        value = true
        let run = waiting
        waiting = []
        lock.unlock()
        run.forEach { $0() }
    }

    /// Runs `action` when this is set, or at once if it already is.
    func whenSet(_ action: @escaping () -> Void) {
        lock.lock()
        if value {
            lock.unlock()
            action()
        } else {
            waiting.append(action)
            lock.unlock()
        }
    }

    func check() throws {
        if isSet { throw Stopped() }
    }
}

/// Asking GitHub which version is the newest. One small request, with nothing about this Mac in it.
enum UpdateFeed {
    static let repository = "ysrdevs/dotbelt"

    /// Trial: DOTBELT_UPDATE_FEED=<url or path> reads a release from there instead, and lets its disk image be a
    /// local file. What may be installed is decided by the signature either way.
    static let override: URL? = ProcessInfo.processInfo.environment["DOTBELT_UPDATE_FEED"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : URL(string: $0) }

    static var source: URL { override ?? URL(string: "https://api.github.com/repos/\(repository)/releases/latest")! }

    static var releasesPage: URL { URL(string: "https://github.com/\(repository)/releases")! }

    /// What the app calls itself when it asks: its name and version, and nothing else.
    static var agent: String { "\(Look.name)/\(AppVersion.running)" }

    /// The question as it is sent. Every header that would otherwise be filled in from this Mac (its languages,
    /// its version of macOS) is given a plain value here.
    static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        return request
    }

    /// A way to ask that keeps nothing: no cookies, no cache, no saved logins.
    static func session(request: TimeInterval, whole: TimeInterval, delegate: URLSessionDelegate? = nil) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = request
        configuration.timeoutIntervalForResource = whole
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    /// The newest published version, or nil when nothing has been published. This waits for the answer, so it
    /// is called off the main thread.
    static func latest(from source: URL = UpdateFeed.source) throws -> UpdateRelease? {
        if source.isFileURL {
            guard let data = try? Data(contentsOf: source) else { throw UpdateError.unreachable }
            guard let release = parse(data, localFiles: true) else { throw UpdateError.unreadable }
            return release
        }
        let session = session(request: 15, whole: 30)
        defer { session.invalidateAndCancel() }
        let done = DispatchSemaphore(value: 0)
        var answer: (Data, HTTPURLResponse)?
        session.dataTask(with: request(source)) { data, response, _ in
            if let data, let http = response as? HTTPURLResponse { answer = (data, http) }
            done.signal()
        }.resume()
        done.wait()
        guard let (data, http) = answer else { throw UpdateError.unreachable }
        switch http.statusCode {
        case 200:
            // Only a feed made up for a trial may name a file or a server on this Mac.
            guard let release = parse(data, localFiles: source.host == "127.0.0.1") else { throw UpdateError.unreadable }
            return release
        // No release yet, or no such repository yet: either way there is nothing to offer.
        case 404: return nil
        case 403, 429: throw UpdateError.busy
        default: throw UpdateError.unreachable
        }
    }

    /// GitHub's description of one release. The version is its tag, the download its first `.dmg`, which has to
    /// come over HTTPS (a made-up feed may also name a file, or a server on this Mac).
    static func parse(_ data: Data, localFiles: Bool) -> UpdateRelease? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = object["tag_name"] as? String, let version = AppVersion(tag),
              object["draft"] as? Bool != true, object["prerelease"] as? Bool != true,
              let assets = object["assets"] as? [[String: Any]] else { return nil }
        for asset in assets {
            guard let name = asset["name"] as? String, name.lowercased().hasSuffix(".dmg"),
                  let link = asset["browser_download_url"] as? String, let image = URL(string: link),
                  image.scheme == "https" || (localFiles && (image.isFileURL || image.host == "127.0.0.1")) else { continue }
            let page = (object["html_url"] as? String).flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
            // A size that is no size is as good as none: the download is then held to the limit alone.
            let size = (asset["size"] as? NSNumber)?.int64Value
            return UpdateRelease(version: version.description, notes: notes(object["body"] as? String ?? ""),
                                 page: page ?? releasesPage, image: image, size: size.flatMap { $0 > 0 ? $0 : nil })
        }
        return nil
    }

    /// The release's text up to its Install or Checksum heading.
    static func notes(_ body: String) -> String {
        var kept: [String] = []
        for line in body.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let heading = line.trimmingCharacters(in: .whitespaces)
            if heading.hasPrefix("#") {
                let title = heading.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces).lowercased()
                if title.hasPrefix("install") || title.hasPrefix("checksum") { break }
            }
            kept.append(line)
        }
        return String(kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines).prefix(6000))
    }
}

/// Fetching a new version and putting it where the running one is.
///
/// Nothing is trusted because of where it came from. The disk image is opened read-only, and the app inside is
/// installed only if macOS confirms three things about it: it is Dotbelt, it was signed with the developer's
/// Developer ID, and Apple has notarized it. Every part of it is checked, the two libraries in its Frameworks
/// folder included. Its version also has to be newer than the one running, so an old release cannot be put
/// back. The copy that was checked is the copy that is installed.
///
/// The rule names the developer's team outright and does not look at how the running copy is signed: a copy
/// built from the sources, signed by nobody, is offered the same releases and held to the same rule as any other.
enum UpdateInstaller {
    /// What a prepared update is: a checked copy waiting beside the app, or, where the app cannot replace
    /// itself, the checked disk image for the person to open.
    enum Prepared {
        case staged(URL, work: URL)
        case byHand(image: URL, why: String)
    }

    enum Step { case downloading(Double), checking }

    static let identifier = "com.ysr.dotbelt"

    /// The Developer ID team every release is signed by.
    static let team = "9RCV543M32"

    static let requirement = "anchor apple generic and identifier \"\(identifier)\""
        + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        + " and certificate leaf[subject.OU] = \"\(team)\" and notarized"

    private static let largest: Int64 = 400 << 20

    /// The folder a trial run or the checks keep to. Downloads are then checked in there, and a copy that
    /// replaces an app in there is made ready in there too, so that nothing is left anywhere else.
    static var scratchHome: URL? = ProcessInfo.processInfo.environment["DOTBELT_OUTPUT"].map { URL(fileURLWithPath: $0, isDirectory: true) }

    /// Where a download is kept while it is checked: the temporary folder, or the scratch folder of a trial run.
    static var workRoot: URL {
        scratchHome?.appendingPathComponent("Updates", isDirectory: true) ?? FileManager.default.temporaryDirectory
    }

    /// Downloads the release, checks it, and gets it ready to take the place of the app at `destination`.
    /// `rule` is what the app inside has to satisfy; only the checks pass one of their own, to try the steps
    /// after the check on a copy that Apple has never seen. This waits, so it is called off the main thread.
    static func prepare(
        _ release: UpdateRelease, destination: URL, running: AppVersion, rule: String = requirement,
        stop: UpdateStop = UpdateStop(), report: @escaping (Step) -> Void
    ) throws -> Prepared {
        let fm = FileManager.default
        let work = workRoot.appendingPathComponent("\(Look.name)-update-\(UUID().uuidString)", isDirectory: true)
        do { try fm.createDirectory(at: work, withIntermediateDirectories: true) } catch { throw UpdateError.download }
        var keep = false
        defer { if !keep { try? fm.removeItem(at: work) } }

        let image = work.appendingPathComponent("\(Look.name)-\(release.version).dmg")
        if release.image.isFileURL {
            do { try fm.copyItem(at: release.image, to: image) } catch { throw UpdateError.download }
        } else {
            try Download.run(release.image, to: image, expecting: release.size, stop: stop, progress: { report(.downloading($0)) })
        }
        let size = ((try? fm.attributesOfItem(atPath: image.path))?[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0, size <= largest else { throw UpdateError.tooBig }
        if let expected = release.size, expected != size { throw UpdateError.tooBig }
        try stop.check()
        report(.checking)

        // Opened where nothing shows it: not in the Finder, not on the desktop, not under /Volumes.
        let mount = work.appendingPathComponent("image", isDirectory: true)
        guard attach(image, at: mount) else { throw UpdateError.image }
        var mounted = true
        func unmount() {
            guard mounted else { return }
            mounted = false
            detach(mount)
        }
        defer { unmount() }

        let inside = mount.appendingPathComponent("\(Look.name).app")
        let values = try? inside.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values?.isDirectory == true, values?.isSymbolicLink != true else { throw UpdateError.noApp }
        try verify(inside, newerThan: running, rule: rule)
        try stop.check()

        if let why = whyNotInPlace(destination) {
            unmount()
            keep = true
            return .byHand(image: image, why: why)
        }
        // Beside the app, on its own volume, so that taking its place is a rename.
        guard let folder = stagingFolder(for: destination) else {
            unmount()
            keep = true
            return .byHand(image: image, why: "there is nowhere beside it to put the new copy")
        }
        let staged = folder.appendingPathComponent(destination.lastPathComponent)
        do {
            try fm.copyItem(at: inside, to: staged)
            // The copy is what will run, so the copy is what gets checked.
            try verify(staged, newerThan: running, rule: rule)
            try stop.check()
        } catch {
            try? fm.removeItem(at: folder)
            if error is Stopped { throw error }
            throw (error as? UpdateError) ?? UpdateError.image
        }
        return .staged(staged, work: folder)
    }

    /// The two programs of macOS that open a disk image. `hdiutil` is the one every macOS this app runs on
    /// has; newer versions of macOS say it is on its way out and name `diskutil image` in its place, so that
    /// is tried when the first will not do it.
    enum Opener: CaseIterable { case hdiutil, diskutil }

    /// Opens a disk image at `mount`, read-only and out of sight. False when it would not open.
    static func attach(_ image: URL, at mount: URL, with openers: [Opener] = Opener.allCases) -> Bool {
        try? FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        for opener in openers {
            switch opener {
            case .hdiutil:
                if run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, image.path]) == 0 { return true }
            case .diskutil:
                if run("/usr/sbin/diskutil", ["image", "attach", "--readOnly", "--nobrowse", "--mountPoint", mount.path, image.path]) == 0 { return true }
            }
        }
        return false
    }

    /// Closes an image opened at `mount`.
    @discardableResult
    static func detach(_ mount: URL, with openers: [Opener] = Opener.allCases) -> Bool {
        for opener in openers {
            switch opener {
            case .hdiutil:
                if run("/usr/bin/hdiutil", ["detach", mount.path]) == 0 || run("/usr/bin/hdiutil", ["detach", "-force", mount.path]) == 0 { return true }
            case .diskutil:
                if run("/usr/sbin/diskutil", ["eject", mount.path]) == 0 { return true }
            }
        }
        return false
    }

    /// A new folder on the volume of `destination` for the copy that will replace it. For an app inside a trial
    /// run's scratch folder, the folder is made there too, so the run leaves nothing anywhere else.
    static func stagingFolder(for destination: URL) -> URL? {
        let fm = FileManager.default
        if let scratch = scratchHome?.resolvingSymlinksInPath().path, destination.resolvingSymlinksInPath().path.hasPrefix(scratch + "/") {
            let folder = workRoot.appendingPathComponent("\(Look.name)-staged-\(UUID().uuidString)", isDirectory: true)
            return (try? fm.createDirectory(at: folder, withIntermediateDirectories: true)) != nil ? folder : nil
        }
        return try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
    }

    /// Throws unless the app at `url` is Dotbelt, signed by its developer, notarized by Apple and newer than
    /// `running`. Returns its version.
    @discardableResult
    static func verify(_ url: URL, newerThan running: AppVersion, rule: String = requirement) throws -> AppVersion {
        guard satisfies(url, rule) else { throw UpdateError.signature }
        // The Info.plist is covered by the signature just checked.
        let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        guard let text = info?["CFBundleShortVersionString"] as? String, let version = AppVersion(text) else { throw UpdateError.signature }
        guard version > running else { throw UpdateError.notNewer(version.description) }
        return version
    }

    /// Whether macOS finds the code at `url` whole, every part of it, and signed as `rule` says. The parts are
    /// the program, every file sealed with it, and the code nested inside: the libraries in Frameworks.
    static func satisfies(_ url: URL, _ rule: String) -> Bool {
        var code: SecStaticCode?
        var wanted: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &wanted) == errSecSuccess, let wanted else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidityWithErrors(code, flags, wanted, nil) == errSecSuccess
    }

    /// Why the app at `destination` cannot be replaced where it is, or nil when it can.
    static func whyNotInPlace(_ destination: URL) -> String? {
        guard destination.pathExtension == "app" else { return "this copy is not an app in a folder" }
        if destination.path.contains("/AppTranslocation/") { return "macOS is running it from a temporary place" }
        let folder = destination.deletingLastPathComponent()
        if access(folder.path, W_OK) != 0 { return "it may not change the folder it is in" }
        if (try? folder.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true { return "it is on a disk that cannot be changed" }
        return nil
    }

    /// Puts the checked copy where the app is, in one step where the disk allows it, and removes the old one.
    /// The app goes over whole, as the one folder it is, so what is inside it goes with it.
    static func swap(staged: URL, work: URL, destination: URL) throws {
        let fm = FileManager.default
        if renamex_np(staged.path, destination.path, UInt32(RENAME_SWAP)) != 0 {
            let aside = work.appendingPathComponent("old-" + destination.lastPathComponent)
            try fm.moveItem(at: destination, to: aside)
            do {
                try fm.moveItem(at: staged, to: destination)
            } catch {
                try? fm.moveItem(at: aside, to: destination)
                throw error
            }
        }
        // What is left in the folder made for this is the old copy.
        try? fm.removeItem(at: work)
    }

    /// Starts the app at `url` once this process has gone, the way this one was started: the same arguments and
    /// the same DOTBELT_ switches, which is what keeps a trial copy a trial copy.
    static func relaunch(_ url: URL) {
        var arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; shift; exec /usr/bin/open \"$@\"", "sh", "\(ProcessInfo.processInfo.processIdentifier)", "-n", url.path]
        for (key, value) in ProcessInfo.processInfo.environment where key.hasPrefix("DOTBELT_") {
            arguments += ["--env", "\(key)=\(value)"]
        }
        let own = Array(CommandLine.arguments.dropFirst())
        if !own.isEmpty { arguments += ["--args"] + own }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    @discardableResult
    private static func run(_ tool: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}

/// One download to a file, reporting how far along it is.
private final class Download: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let expecting: Int64?
    private let progress: (Double) -> Void
    private let done = DispatchSemaphore(value: 0)
    private var failure: Error?
    private var saved = false

    private init(destination: URL, expecting: Int64?, progress: @escaping (Double) -> Void) {
        self.destination = destination
        self.expecting = expecting
        self.progress = progress
    }

    static func run(_ source: URL, to destination: URL, expecting: Int64?, stop: UpdateStop, progress: @escaping (Double) -> Void) throws {
        let download = Download(destination: destination, expecting: expecting, progress: progress)
        let session = UpdateFeed.session(request: 30, whole: 900, delegate: download)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: source)
        request.setValue(UpdateFeed.agent, forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        let task = session.downloadTask(with: request)
        stop.whenSet { task.cancel() }
        task.resume()
        download.done.wait()
        if let failure = download.failure { throw failure }
        guard download.saved else { throw UpdateError.download }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : (expecting ?? 0)
        if total > 0 { progress(min(1, Double(totalBytesWritten) / Double(total))) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else { failure = UpdateError.download; return }
        do {
            try FileManager.default.moveItem(at: location, to: destination)
            saved = true
        } catch {
            failure = UpdateError.download
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            failure = (error as? URLError)?.code == .cancelled ? Stopped() : UpdateError.download
        }
        done.signal()
    }
}
