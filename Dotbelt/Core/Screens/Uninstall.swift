import AppKit
import Darwin
import Foundation

/// Finds what an app has left around the Mac, and moves the app and its leftovers to the Trash.
///
/// Matching is narrow on purpose. A file or folder is the app's when it is named for the app's own
/// identifier (exactly, or the identifier, a dot and more) or, in the three folders where apps go by
/// their plain name, exactly for the app. One that another app has the better claim to is left alone,
/// and when another copy of the same app is installed only the app itself goes. Only the folders apps
/// are meant to keep their things in are looked at, one level deep.
///
/// One of Apple's own apps is matched by its identifier alone and only in the person's Library: Apple's
/// apps share folders named for each other, and what sits in the Mac's Library under an Apple name
/// belongs to macOS.
enum Uninstall {
    /// An app, as its own files describe it.
    struct App: Identifiable, Hashable {
        var id: URL { url }
        let url: URL
        /// The name Finder shows: the file's, without ".app".
        let name: String
        /// Such as "com.example.app". Nil when it has none.
        let identifier: String?
        /// Every name it goes by, in lower case: the file's and the ones written inside it.
        let names: Set<String>
    }

    /// Where to look. The real places are the usual ones; the checks give made-up ones.
    struct Places {
        /// The folders apps are installed in. These are the apps on offer.
        var applications: [URL]
        /// The person's own Library.
        var library: URL
        /// The Library every account shares. What is found there usually needs an administrator.
        var shared: URL?
        /// Where installers leave their receipts.
        var receipts: URL?
        /// Where macOS itself lives. Apps in there are never offered, and a name one of them goes by is
        /// never taken as another app's.
        var system: URL?
        /// Where the app with this identifier is kept, when this Mac knows of one that is not in the
        /// folders above. Something named for such an app is left for it.
        var whereabouts: (String) -> URL? = { _ in nil }

        static var real: Places {
            let home = FileManager.default.homeDirectoryForCurrentUser
            return Places(
                applications: [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")],
                library: home.appendingPathComponent("Library"), shared: URL(fileURLWithPath: "/Library"),
                receipts: URL(fileURLWithPath: "/private/var/db/receipts"), system: URL(fileURLWithPath: "/System"),
                whereabouts: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            )
        }
    }

    /// One thing an uninstall would move to the Trash.
    struct Item: Identifiable, Hashable {
        enum Kind: String {
            case app, support, caches, settings, state, web, logs, container, background, helper, receipt

            var title: String {
                switch self {
                case .app: return "The app"
                case .support: return "Support files"
                case .caches: return "Caches"
                case .settings: return "Settings"
                case .state: return "Saved windows"
                case .web: return "Web data"
                case .logs: return "Logs"
                case .container: return "Container"
                case .background: return "Background item"
                case .helper: return "Helper tool"
                case .receipt: return "Install receipt"
                }
            }
        }

        var id: URL { url }
        let url: URL
        let kind: Kind
        /// Nil where it was not measured: macOS keeps what is inside another app's container private.
        let bytes: Int64?
        /// False when this account may not move it. It is shown, and left where it is.
        let movable: Bool
    }

    /// An app and everything found that is its own.
    struct Plan {
        let app: App
        /// The app first, then its leftovers in the order of the folders they were found in.
        var items: [Item]
        /// True when another installed copy has the same identifier, so the files they share were left out.
        var shares = false
        /// The folders the leftovers were found in. Nothing is ever moved from anywhere else.
        fileprivate(set) var folders: Set<String> = []

        var leftovers: [Item] { items.filter { $0.kind != .app } }
    }

    // The folders of a Library that apps keep their things in, what is kept there, and whether things
    // there go by the app's plain name as well as by its identifier.
    private static let own: [(String, Item.Kind, Bool)] = [
        ("Application Support", .support, true), ("Caches", .caches, true), ("Preferences", .settings, false),
        ("Preferences/ByHost", .settings, false), ("Saved Application State", .state, false), ("HTTPStorages", .web, false),
        ("WebKit", .web, false), ("Cookies", .web, false), ("Logs", .logs, true),
        ("Application Scripts", .container, false), ("LaunchAgents", .background, false),
    ]
    private static let everyones: [(String, Item.Kind, Bool)] = [
        ("Application Support", .support, true), ("Caches", .caches, true), ("Preferences", .settings, false),
        ("Logs", .logs, true), ("LaunchAgents", .background, false), ("LaunchDaemons", .background, false),
        ("PrivilegedHelperTools", .helper, false),
    ]
    /// The endings a file named for an app can have.
    private static let endings: Set<String> = ["plist", "savedstate", "binarycookies", "bom", "lockfile"]
    /// Where an app keeps the smaller programs that are parts of it.
    private static let parts = ["Contents/Library/LoginItems", "Contents/PlugIns", "Contents/XPCServices", "Contents/Helpers"]

    /// Reads an app's name and identifier. Nil when `url` is not an app.
    static func app(at url: URL) -> App? {
        guard url.pathExtension.lowercased() == "app", url.isFolder else { return nil }
        // An iPhone app on a Mac keeps its details one step further in.
        let info = ["Contents/Info.plist", "WrappedBundle/Info.plist"].lazy
            .compactMap { NSDictionary(contentsOf: url.appendingPathComponent($0)) }.first
        let name = url.deletingPathExtension().lastPathComponent
        let more = ["CFBundleDisplayName", "CFBundleName"].compactMap { info?[$0] as? String }
        return App(
            url: url, name: name, identifier: info?["CFBundleIdentifier"] as? String,
            names: Set(([name] + more).map { $0.lowercased() })
        )
    }

    /// The apps on offer, by name: those in the applications folders and in the folders inside them,
    /// one level down. The apps that are part of macOS are left out.
    static func apps(_ places: Places) -> [App] {
        var seen: Set<String> = []
        return places.applications.flatMap { bundles(in: $0) }
            .filter { !isSystem($0.url, places) && seen.insert(real($0.url)).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func bundles(in folder: URL) -> [App] {
        entries(in: folder).flatMap { name -> [App] in
            let url = folder.appendingPathComponent(name)
            if let app = app(at: url) { return [app] }
            return url.isFolder ? entries(in: url).compactMap { app(at: url.appendingPathComponent($0)) } : []
        }
    }

    /// The apps that come with macOS, whose names and identifiers are spoken for.
    private static func builtIn(_ places: Places) -> [App] {
        guard let system = places.system else { return [] }
        return ["Applications", "Library/CoreServices/Applications", "Volumes/Preboot/Cryptexes/App/System/Applications"]
            .flatMap { bundles(in: system.appendingPathComponent($0)) }
    }

    /// Whether something is part of macOS, going by where it really is.
    private static func isSystem(_ url: URL, _ places: Places) -> Bool {
        guard let system = places.system else { return false }
        return real(url).hasPrefix(real(system) + "/")
    }

    /// What is in a folder, by name, without the hidden things.
    private static func entries(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    /// Finds everything that belongs to the app at `url`. It reads folders and measures them, so it
    /// is not for the main thread. `bytes` is the app's size where it is already known.
    static func plan(for url: URL, in places: Places, bytes: Int64? = nil) throws -> Plan {
        guard let app = app(at: url) else { throw Problem("\(url.lastPathComponent) is not an app.") }
        if isSystem(url, places) { throw Problem("\(app.name) is part of macOS and cannot be removed.") }
        var plan = Plan(app: app, items: [Item(url: url, kind: .app, bytes: bytes ?? size(url), movable: movable(url))])
        // Without a proper identifier there is nothing safe to match by.
        guard let identifier = app.identifier, identifier.count >= 5, identifier.contains(".") else { return plan }
        let id = identifier.lowercased()
        let here = real(url)
        let installed = apps(places).filter { real($0.url) != here }
        // A second copy of the same app (a beta beside the release, a renamed duplicate) uses the same files.
        if installed.contains(where: { $0.identifier?.lowercased() == id }) {
            plan.shares = true
            return plan
        }
        let others = installed + builtIn(places)
        let apple = id.hasPrefix("com.apple.")
        let taken = Set(others.flatMap(\.names))
        let names = apple ? [] : app.names.filter { $0.count >= 4 && !taken.contains($0) }

        // An identifier of two parts, such as "com.maker", is as good as the maker's whole address:
        // "com.maker.other" is then more likely another of the maker's things than a part of this app.
        let broad = id.split(separator: ".").count < 3

        func named(_ entry: String) -> Bool {
            let lower = entry.lowercased()
            guard lower == id || lower.hasPrefix(id + ".") else { return false }
            if broad, lower != id, !endings.contains(String(lower.dropFirst(id.count + 1))) { return false }
            // "com.maker.app.helper" may be another app's own identifier: that app has the better claim.
            if others.contains(where: { other in
                guard let theirs = other.identifier?.lowercased(), theirs.count > id.count else { return false }
                return lower == theirs || lower.hasPrefix(theirs + ".")
            }) { return false }
            // The same goes for an app kept somewhere else, unless it is a part of this one.
            var candidate = entry
            while candidate.count > id.count {
                if let home = places.whereabouts(candidate).map(real), home != here, !home.hasPrefix(here + "/") { return false }
                guard let dot = candidate.lastIndex(of: ".") else { break }
                candidate = String(candidate[..<dot])
            }
            return true
        }

        var found: Set<String> = []
        func add(_ url: URL, _ kind: Item.Kind, measured: Bool = true) {
            let folder = real(url.deletingLastPathComponent())
            guard found.insert(folder + "/" + url.lastPathComponent).inserted else { return }
            plan.folders.insert(folder)
            plan.items.append(Item(url: url, kind: kind, bytes: measured ? size(url) : nil, movable: movable(url)))
        }
        /// Whether a launch file, whatever it is called, starts a program that is inside this app.
        func starts(_ file: URL) -> Bool {
            guard file.pathExtension.lowercased() == "plist", let command = LoginItems.command(file) else { return false }
            return [command.program, command.target].contains { path in
                guard let path, path.hasPrefix("/") else { return false }
                return real(URL(fileURLWithPath: path)).hasPrefix(here + "/")
            }
        }
        func look(_ root: URL, _ folders: [(String, Item.Kind, Bool)]) {
            for (folder, kind, plainly) in folders {
                let home = root.appendingPathComponent(folder, isDirectory: true)
                for entry in entries(in: home) {
                    let file = home.appendingPathComponent(entry)
                    if named(entry) || (plainly && names.contains(entry.lowercased())) || (kind == .background && starts(file)) {
                        add(file, kind)
                    }
                }
            }
        }

        look(places.library, own)
        // Another app's container is private, and even listing the folder they sit in makes macOS ask
        // the person. So the names this app's containers can have are looked for one by one, and what
        // is inside is left unmeasured.
        let pieces = parts.flatMap { folder in
            entries(in: url.appendingPathComponent(folder)).compactMap {
                NSDictionary(contentsOf: url.appendingPathComponent(folder).appendingPathComponent($0).appendingPathComponent("Contents/Info.plist"))?["CFBundleIdentifier"] as? String
            }
        }.filter { $0.lowercased().hasPrefix(id + ".") && named($0) }
        for name in [identifier] + pieces.sorted() {
            let container = places.library.appendingPathComponent("Containers").appendingPathComponent(name)
            if exists(container) { add(container, .container, measured: false) }
        }
        let group = places.library.appendingPathComponent("Group Containers").appendingPathComponent("group." + identifier)
        if exists(group) { add(group, .container, measured: false) }

        if !apple {
            if let shared = places.shared { look(shared, everyones) }
            if let receipts = places.receipts {
                for entry in entries(in: receipts) where named(entry) { add(receipts.appendingPathComponent(entry), .receipt) }
            }
        }
        return plan
    }

    /// Moves the chosen things of a plan to the Trash, where they can be put back from: the app first,
    /// and if the app will not go, nothing else is touched. Returns what was moved, and what was not
    /// with the reason.
    static func trash(_ plan: Plan, _ chosen: Set<URL>) -> (moved: [Item], stuck: [(item: Item, why: String)]) {
        var moved: [Item] = [], stuck: [(item: Item, why: String)] = []
        for item in plan.items where chosen.contains(item.url) {
            // Only the app, and what was found in the folders that were looked in, can go.
            let known = item.kind == .app
                ? item.url == plan.app.url
                : plan.folders.contains(real(item.url.deletingLastPathComponent()))
            guard known, !item.url.lastPathComponent.isEmpty else {
                stuck.append((item, "This is not one of the app's things."))
                continue
            }
            guard exists(item.url) else { continue }
            do {
                try Bin.move(item.url)
                moved.append(item)
            } catch {
                stuck.append((item, movable(item.url) ? "It could not be moved to the Trash." : "Needs an administrator."))
                if item.kind == .app { break }
            }
        }
        return (moved, stuck)
    }

    /// Where something really is, with every link on the way followed as far as the path exists.
    /// Paths are compared this way, so that two ways to one place count as the same place.
    static func real(_ url: URL) -> String {
        var parts = url.pathComponents
        var rest: [String] = []
        while parts.count > 1 {
            if let found = realpath(NSString.path(withComponents: parts), nil) {
                defer { free(found) }
                return rest.reduce(String(cString: found)) { ($0 as NSString).appendingPathComponent($1) }
            }
            rest.insert(parts.removeLast(), at: 0)
        }
        return url.path
    }

    /// Whether something is there, without following it if it is a link.
    private static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    /// The size of a file, or of everything in a folder. A link counts as itself, not as what it leads to.
    static func size(_ url: URL) -> Int64 {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return 0 }
        return info.st_mode & S_IFMT == S_IFDIR ? url.bytes : Int64(info.st_size)
    }

    /// Whether this account can move something to the Trash without being asked for a password: the
    /// folder it is in must let it go, it must not be locked, and a folder must itself be open to
    /// change, since moving it rewrites where it says it is.
    static func movable(_ url: URL) -> Bool {
        var info = stat(), above = stat()
        let parent = url.deletingLastPathComponent().path
        guard lstat(url.path, &info) == 0, stat(parent, &above) == 0, access(parent, W_OK) == 0 else { return false }
        if info.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) != 0 { return false }
        // In a shared folder that only lets people remove their own things.
        if above.st_mode & S_ISVTX != 0, info.st_uid != getuid(), above.st_uid != getuid() { return false }
        return info.st_mode & S_IFMT != S_IFDIR || access(url.path, W_OK) == 0
    }
}
