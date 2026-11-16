import Darwin
import Foundation

/// Reads what macOS starts by itself: the launch agents and daemons that apps leave in the three launch
/// folders. The apps under "Open at Login" in System Settings are kept private by macOS, so they are
/// not here. Nothing is ever loaded, unloaded or switched: the files are only read, and one of the
/// person's own can be moved to the Trash.
enum LoginItems {
    /// The three folders macOS looks in.
    struct Places {
        /// The person's own agents, which run as them when they log in.
        var mine: URL
        /// Agents put there for every account on the Mac.
        var everyone: URL
        /// Daemons, which run as the system from startup.
        var system: URL

        static var real: Places {
            Places(
                mine: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents"),
                everyone: URL(fileURLWithPath: "/Library/LaunchAgents"), system: URL(fileURLWithPath: "/Library/LaunchDaemons")
            )
        }
    }

    enum Whose: String, CaseIterable {
        case mine, everyone, system

        var title: String {
            switch self {
            case .mine: return "Yours"
            case .everyone: return "All users"
            case .system: return "System"
            }
        }
    }

    /// What makes it start.
    enum Starts: String {
        case login, startup, kept, timed, asked, off

        var words: String {
            switch self {
            case .login: return "At login"
            case .startup: return "At startup"
            case .kept: return "Kept running"
            case .timed: return "On a schedule"
            case .asked: return "When needed"
            case .off: return "Switched off"
            }
        }
    }

    /// What a launch file says to run.
    struct Command: Equatable {
        var program: String?
        /// What the program is given.
        var arguments: [String] = []
        /// The file that does the work: the program, or the script a shell is told to run.
        var target: String?
    }

    /// One thing that starts by itself, as its file describes it.
    struct Item: Identifiable, Equatable {
        var id: String { file.path }
        /// The file in the launch folder.
        let file: URL
        let whose: Whose
        /// The name macOS knows it by, such as "com.example.app.agent".
        var label: String
        /// A name to read: "Agent", "Nightly Backup".
        var name: String
        var command = Command()
        /// Whether the file that does the work is still there. Nil when it cannot be told.
        var exists: Bool?
        /// The app it belongs to or, failing that, the maker's name taken from its label.
        var owner: String?
        /// That app, when it is on this Mac.
        var app: URL?
        var starts = Starts.asked
        /// Whether macOS has it loaded for this account. Nil for the system's, which it will not say.
        var loaded: Bool?
        var running = false
        /// True when the file is not something macOS could read either.
        var unreadable = false

        var missing: Bool { exists == false }
        /// What to list it under: whose it is, or its own name when that is not known.
        var title: String { owner ?? name }
    }

    /// What is going on at this moment: what macOS has loaded for this account, and what is running.
    struct Live: Equatable {
        /// The labels macOS has loaded for this account.
        var loaded: Set<String> = []
        /// Those of them that are running.
        var running: Set<String> = []
        /// The program of everything running on the Mac.
        var programs: Set<String> = []
    }

    /// Everything in the three folders: the person's own first, each folder by owner. `apps` are the
    /// installed apps, for telling whose each one is. Without `live`, nothing is said about what is
    /// loaded or running.
    static func read(_ places: Places, apps: [Uninstall.App] = [], live: Live? = nil) -> [Item] {
        var items: [Item] = []
        for (folder, whose) in [(places.mine, Whose.mine), (places.everyone, .everyone), (places.system, .system)] {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            let found = names.filter { $0.lowercased().hasSuffix(".plist") && !$0.hasPrefix(".") }
                .map { item(folder.appendingPathComponent($0), whose, apps, live) }
            items += found.sorted {
                let order = $0.title.localizedStandardCompare($1.title)
                return order == .orderedSame ? $0.label < $1.label : order == .orderedAscending
            }
        }
        return items
    }

    /// What a launch file says to run. Nil when the file cannot be read.
    static func command(_ file: URL) -> Command? {
        contents(file).map(command)
    }

    private static func contents(_ file: URL) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: file.path) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    /// The programs that only run something else, which is then the thing to look for.
    private static let runners: Set<String> = [
        "sh", "bash", "zsh", "dash", "ksh", "env", "nohup", "caffeinate", "open", "osascript", "python", "python3",
        "ruby", "perl", "node", "java",
    ]

    private static func command(_ plist: [String: Any]) -> Command {
        let all = plist["ProgramArguments"] as? [String] ?? []
        var command = Command(program: plist["Program"] as? String ?? all.first, arguments: Array(all.dropFirst()))
        command.target = command.program
        // For a shell and the like, the work is done by the first whole path it is given.
        if let program = command.program, runners.contains((program as NSString).lastPathComponent) {
            command.target = command.arguments.first { $0.hasPrefix("/") } ?? program
        }
        return command
    }

    private static func item(_ file: URL, _ whose: Whose, _ apps: [Uninstall.App], _ live: Live?) -> Item {
        let stem = file.deletingPathExtension().lastPathComponent
        guard let plist = contents(file) else {
            return Item(file: file, whose: whose, label: stem, name: plain(stem), unreadable: true)
        }
        var item = Item(file: file, whose: whose, label: plist["Label"] as? String ?? stem, name: "")
        item.command = command(plist)
        if let target = item.command.target, target.hasPrefix("/") {
            item.exists = FileManager.default.fileExists(atPath: target)
        }

        // KeepAlive is "yes", or a list of the conditions under which to keep it alive.
        let kept = plist["KeepAlive"] as? Bool ?? (plist["KeepAlive"] is [String: Any])
        if plist["Disabled"] as? Bool == true {
            item.starts = .off
        } else if kept {
            item.starts = .kept
        } else if plist["RunAtLoad"] as? Bool == true {
            item.starts = whose == .system ? .startup : .login
        } else if plist["StartInterval"] != nil || plist["StartCalendarInterval"] != nil {
            item.starts = .timed
        }

        // Whose it is: the app its program sits inside, the app it names, or the app its label is
        // named for. Failing all three, the maker's name from the label.
        func identified(_ id: String) -> Uninstall.App? {
            apps.first { $0.identifier?.lowercased() == id.lowercased() }
        }
        let label = item.label.lowercased()
        let namesake = apps.filter { app in
            guard let id = app.identifier?.lowercased(), id.contains(".") else { return false }
            return label == id || label.hasPrefix(id + ".")
        }.max { ($0.identifier ?? "").count < ($1.identifier ?? "").count }
        let associated = plist["AssociatedBundleIdentifiers"]
        let named = ((associated as? [String]) ?? (associated as? String).map { [$0] } ?? []).compactMap(identified).first
        if let inside = [item.command.target, item.command.program].compactMap({ $0 }).compactMap(bundle).first {
            item.owner = inside.deletingPathExtension().lastPathComponent
            if inside.isFolder { item.app = inside }
        } else if let app = named ?? namesake {
            item.owner = app.name
            item.app = app.url
        } else {
            let parts = item.label.split(separator: ".")
            if parts.count >= 3 { item.owner = capital(String(parts[1])) }
        }
        item.name = plain(item.label, without: namesake?.identifier)
        // "Tidewatch Menu" of Tidewatch is its "Menu".
        if let owner = item.owner, item.name.lowercased().hasPrefix(owner.lowercased() + " ") {
            item.name = String(item.name.dropFirst(owner.count + 1))
        }
        if item.name.isEmpty { item.name = item.owner ?? item.label }

        if let live {
            if whose != .system { item.loaded = live.loaded.contains(item.label) }
            // A shell running a script cannot be told from any other shell, so only a program of its
            // own counts as running by being found among what is running.
            let own = item.command.program.flatMap { $0 == item.command.target ? $0 : nil }
            item.running = live.running.contains(item.label) || own.map(live.programs.contains) == true
        }
        return item
    }

    /// The app a path is inside, if it is inside one.
    private static func bundle(_ path: String) -> URL? {
        guard path.hasPrefix("/") else { return nil }
        if let end = path.range(of: ".app/") { return URL(fileURLWithPath: String(path[..<end.upperBound].dropLast())) }
        return path.hasSuffix(".app") ? URL(fileURLWithPath: path) : nil
    }

    /// A name to read, from a label: "com.example.app.sync-helper" gives "Sync Helper". `prefix` is the
    /// identifier of the app it belongs to, which is left off when the label starts with it. Without
    /// one, the first two parts go, which are the maker's address.
    static func plain(_ label: String, without prefix: String? = nil) -> String {
        var parts = label.split(separator: ".").map(String.init)
        let lower = label.lowercased()
        if let prefix = prefix?.lowercased(), lower == prefix || lower.hasPrefix(prefix + ".") {
            parts.removeFirst(min(prefix.split(separator: ".").count, parts.count))
        } else if parts.count > 2 {
            parts.removeFirst(2)
        }
        var words: [String] = []
        for part in parts {
            // "AutoUpdate" is two words, and so is "auto-update".
            var word = ""
            var before: Character?
            for character in part {
                if "-_ ".contains(character) {
                    if !word.isEmpty { words.append(word) }
                    word = ""
                } else {
                    if character.isUppercase, before?.isLowercase == true, !word.isEmpty {
                        words.append(word)
                        word = ""
                    }
                    word.append(character)
                }
                before = character
            }
            if !word.isEmpty { words.append(word) }
        }
        return words.map(capital).joined(separator: " ")
    }

    private static func capital(_ word: String) -> String {
        word.prefix(1).uppercased() + word.dropFirst()
    }

    /// Moves one of the person's own items to the Trash, where it can be put back from. Nothing is
    /// stopped: it is simply not there to start next time.
    static func trash(_ item: Item, in places: Places) throws {
        guard item.whose == .mine,
              Uninstall.real(item.file.deletingLastPathComponent()) == Uninstall.real(places.mine)
        else { throw Problem("Only your own items can be moved from here. The rest need an administrator.") }
        do {
            try Bin.move(item.file)
        } catch {
            throw Problem("\(item.file.lastPathComponent) could not be moved to the Trash.")
        }
    }

    /// Asks macOS what it has loaded for this account, and looks at what is running. It only reads.
    static func live() -> Live {
        var live = loaded(run("/bin/launchctl", ["list"]) ?? "")
        var pids = [pid_t](repeating: 0, count: 8192)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        for index in 0..<max(0, min(count, pids.count)) where pids[index] > 0 {
            if proc_pidpath(pids[index], &buffer, UInt32(buffer.count)) > 0 { live.programs.insert(String(cString: buffer)) }
        }
        return live
    }

    /// Reads the list `launchctl list` prints: a process number or a dash, a status, and a label.
    static func loaded(_ listing: String) -> Live {
        var live = Live()
        for line in listing.split(separator: "\n").dropFirst() {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 3 else { continue }
            let label = String(fields[2])
            live.loaded.insert(label)
            if Int32(fields[0]) != nil { live.running.insert(label) }
        }
        return live
    }

    private static func run(_ tool: String, _ arguments: [String]) -> String? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
