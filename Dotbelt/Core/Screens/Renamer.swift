import Foundation

/// How a batch of files should be renamed.
struct RenameRule: Equatable {
    enum Kind: String, CaseIterable {
        case replace, add, number, capitals
    }

    var kind = Kind.replace
    // Replace
    var find = ""
    var with = ""
    var ignoreCase = false
    // Add
    var text = ""
    var atEnd = false
    // Number
    var base = ""
    var start = 1
    var digits = 2
    // Capitals: "lower", "upper" or "title"
    var capitals = "lower"
}

/// Renames many files at once. This is the one tool that changes the files it is given, so every
/// rename can be undone.
enum Renamer {
    /// The new name for each file, in the same order. The ending (".jpg") is never changed.
    static func names(for files: [URL], rule: RenameRule) -> [String] {
        files.enumerated().map { index, file in
            let ending = file.pathExtension
            let stem = file.deletingPathExtension().lastPathComponent
            var new = stem
            switch rule.kind {
            case .replace:
                if !rule.find.isEmpty {
                    new = stem.replacingOccurrences(of: rule.find, with: rule.with, options: rule.ignoreCase ? [.caseInsensitive] : [])
                }
            case .add:
                new = rule.atEnd ? stem + rule.text : rule.text + stem
            case .number:
                let number = String(rule.start + index)
                let padded = String(repeating: "0", count: max(rule.digits - number.count, 0)) + number
                new = rule.base.isEmpty ? "\(stem) \(padded)" : "\(rule.base) \(padded)"
            case .capitals:
                switch rule.capitals {
                case "upper": new = stem.uppercased()
                case "title": new = stem.capitalized
                default: new = stem.lowercased()
                }
            }
            return ending.isEmpty ? new : "\(new).\(ending)"
        }
    }

    /// What stands in the way of each new name, by position: two files given the same name, a file
    /// already there, or a name that cannot be used. Empty when all is well.
    static func problems(for files: [URL], names: [String]) -> [Int: String] {
        var problems: [Int: String] = [:]
        var seen: [String: Int] = [:]
        let moving = Set(files.map { $0.standardizedFileURL.path.lowercased() })
        for (index, name) in names.enumerated() {
            let target = files[index].deletingLastPathComponent().appendingPathComponent(name)
            let key = target.standardizedFileURL.path.lowercased()
            let stem = (name as NSString).deletingPathExtension
            if stem.trimmingCharacters(in: .whitespaces).isEmpty {
                problems[index] = "The name would be empty"
            } else if name.contains("/") || name.contains(":") {
                problems[index] = "A name cannot contain / or :"
            } else if name.hasPrefix(".") {
                problems[index] = "A name starting with a dot would be hidden"
            } else if let other = seen[key] {
                problems[index] = "Same name as another file"
                problems[other] = "Same name as another file"
            } else if !moving.contains(key), FileManager.default.fileExists(atPath: target.path) {
                problems[index] = "A file with this name is already there"
            }
            seen[key] = index
        }
        return problems
    }

    /// Renames the files. Returns what was moved where, for `undo`. Files whose name does not change are
    /// left alone. It goes by way of temporary names, so files can swap names with each other.
    static func apply(_ files: [URL], names: [String]) throws -> [(from: URL, to: URL)] {
        guard problems(for: files, names: names).isEmpty else { throw Problem("Some of the new names cannot be used.") }
        let manager = FileManager.default
        var steps: [(from: URL, parked: URL, to: URL)] = []
        for (index, file) in files.enumerated() where file.lastPathComponent != names[index] {
            let folder = file.deletingLastPathComponent()
            steps.append((file, folder.appendingPathComponent(".renaming-\(UUID().uuidString)"), folder.appendingPathComponent(names[index])))
        }
        var parked = 0
        do {
            for step in steps {
                try manager.moveItem(at: step.from, to: step.parked)
                parked += 1
            }
        } catch {
            // Put back whatever was moved aside.
            for step in steps.prefix(parked) { try? manager.moveItem(at: step.parked, to: step.from) }
            throw Problem("The files could not be renamed: \(error.localizedDescription)")
        }
        var done: [(from: URL, to: URL)] = []
        for step in steps {
            do {
                try manager.moveItem(at: step.parked, to: step.to)
                done.append((step.from, step.to))
            } catch {
                try? manager.moveItem(at: step.parked, to: step.from)
            }
        }
        if done.count < steps.count { throw Problem("\(steps.count - done.count) files could not be renamed and were left as they were.") }
        return done
    }

    /// Gives every file its old name back.
    static func undo(_ moves: [(from: URL, to: URL)]) throws {
        _ = try apply(moves.map(\.to), names: moves.map { $0.from.lastPathComponent })
    }
}
