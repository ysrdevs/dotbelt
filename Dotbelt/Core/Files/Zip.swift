import Foundation
import UniformTypeIdentifiers

/// Packs files and folders into one zip archive, leaving out the hidden files a Mac scatters about.
struct Zip: FileTool {
    let info = ToolInfo(
        id: "zip", name: "Zip", summary: "Pack files and folders into one zip archive.",
        group: .files, symbol: "doc.zipper", words: ["compress", "archive", "pack", "bundle", "squeeze"]
    )
    let accepts: [UTType] = [.item]
    let takesFolders = true
    let verb = "Zip"
    let doing = "Zipping"
    let together = true
    // What goes into an archive is not joined end to end, so the order it is listed in is nothing to choose.
    let inOrder = false

    /// What never goes into an archive: the Finder's notes on how a folder is laid out, and the
    /// folders of spare parts that other archives leave behind.
    private static let leftOut = [".DS_Store", "*/.DS_Store", "__MACOSX", "__MACOSX/*", "*/__MACOSX", "*/__MACOSX/*"]

    func run(_ job: Job) throws -> [Output] {
        var seen: Set<String> = []
        let items = job.inputs.filter { seen.insert($0.standardizedFileURL.path).inserted }
        guard let first = items.first else { throw Problem("There is nothing to zip.") }
        for item in items where (try? FileManager.default.attributesOfItem(atPath: item.path)) == nil {
            throw Problem("\(item.lastPathComponent) is no longer there.")
        }

        // zip names things by where they are from the folder it is run in, so it is run once in each
        // folder that things come from, adding to the same archive.
        var taken: Set<String> = [], groups: [(folder: URL, names: [String])] = [], spare: URL?
        defer { if let spare { try? FileManager.default.removeItem(at: spare) } }
        for item in items {
            var name = item.lastPathComponent, folder = item.deletingLastPathComponent()
            if taken.contains(name.lowercased()) {
                // Two things with one name would land on top of each other inside the archive. The
                // later one goes in as a copy with a number after its name.
                let stem = item.deletingPathExtension().lastPathComponent, ending = item.pathExtension.isEmpty ? "" : "." + item.pathExtension
                var number = 2
                repeat {
                    name = "\(stem) \(number)\(ending)"
                    number += 1
                } while taken.contains(name.lowercased())
                let home = spare ?? job.newFolder("Zip working copies")
                spare = home
                do {
                    try FileManager.default.copyItem(at: item, to: home.appendingPathComponent(name))
                } catch {
                    throw Problem("\(item.lastPathComponent) could not be read.")
                }
                folder = home
            }
            taken.insert(name.lowercased())
            if let index = groups.firstIndex(where: { $0.folder == folder }) {
                groups[index].names.append(name)
            } else {
                groups.append((folder, [name]))
            }
        }

        let whole = items.count > 1 ? "Archive" : first.isFolder ? first.lastPathComponent : first.deletingPathExtension().lastPathComponent
        let place = job.place(whole, "zip")
        let total = max(items.reduce(0) { $0 + Zip.count($1) }, 1)
        var added = 0
        do {
            for group in groups {
                // -r goes into folders, -y keeps links as links, -X leaves out who owns each file.
                // Names start "./" so that one beginning with a dash is not taken for an instruction.
                let arguments = ["-r", "-y", "-X", place.path] + group.names.map { "./" + $0 } + ["-x"] + Zip.leftOut
                let ended = try Program.run("/usr/bin/zip", arguments, in: group.folder, job: job) { lines in
                    job.progress(Double(added + lines) / Double(total))
                }
                switch ended.status {
                case 0: added += ended.lines.filter { $0.contains("adding: ") }.count
                case 12: break // Nothing here to add once the hidden files were left out.
                case 18: throw Problem("Some of these could not be read, so no archive was made. Check that you are allowed to open them all.")
                default: throw Problem("The archive could not be made.")
                }
            }
            guard added > 0, FileManager.default.fileExists(atPath: place.path) else { throw Problem("There is nothing to zip.") }
        } catch {
            try? FileManager.default.removeItem(at: place)
            throw error
        }
        job.progress(1)
        return [Output(file: place, note: added == 1 ? "1 item" : "\(added) items")]
    }

    /// How many files and folders there are in something, itself included. A link to a folder is one
    /// thing, since it goes in as a link.
    private static func count(_ item: URL) -> Int {
        guard (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              let walker = FileManager.default.enumerator(at: item, includingPropertiesForKeys: nil)
        else { return 1 }
        var count = 1
        while walker.nextObject() != nil { count += 1 }
        return count
    }
}
