import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// Works out a file's checksum: a long number that comes out the same for two files only when they
/// are exactly alike. Given the checksum a download is meant to have, it says whether the file matches.
struct Checksum: EachFileTool {
    let info = ToolInfo(
        id: "checksum", name: "File Checksum", summary: "Work out a file's checksum and compare it.",
        group: .files, symbol: "checkmark.seal", words: ["hash", "sha256", "sha1", "md5", "sha512", "digest", "verify", "integrity", "fingerprint"]
    )
    let accepts: [UTType] = [.data]
    let verb = "Calculate"
    let saves = false
    let doing = "Calculating"
    let options = [
        Option(
            key: "kind", label: "Algorithm",
            kind: .pick(Checksum.kinds.map { ($0.value, $0.name) }), start: "sha256"
        ),
        Option(
            key: "expected", label: "Compare with", kind: .text(prompt: "Paste the checksum it should have"), start: "",
            hint: "Leave empty to just see the checksum."
        ),
    ]

    private static let kinds = [
        (value: "sha256", name: "SHA-256"), (value: "sha1", name: "SHA-1"), (value: "md5", name: "MD5"), (value: "sha512", name: "SHA-512"),
    ]

    func make(_ input: URL, _ job: Job) throws -> Output {
        let kind = Checksum.kinds.first { $0.value == job.settings["kind"] } ?? Checksum.kinds[0]
        let found = try Checksum.hex(of: input, kind: kind.value, job: job)
        // Checksums are often written in capitals, or in groups with spaces between.
        let expected = job.settings["expected"].lowercased().filter { !$0.isWhitespace }
        if expected.isEmpty { return Output(source: input, note: kind.name, text: found) }
        return Output(source: input, note: expected == found ? "Matches" : "Does not match", text: found, failed: expected != found)
    }

    /// The checksum of a file, in small letters. The file is read a piece at a time, so that one far
    /// larger than the Mac's memory can be checked.
    static func hex(of url: URL, kind: String, job: Job? = nil, piece: Int = 1 << 20) throws -> String {
        switch kind {
        case "sha1": return try hex(of: url, with: Insecure.SHA1(), job, piece)
        case "md5": return try hex(of: url, with: Insecure.MD5(), job, piece)
        case "sha512": return try hex(of: url, with: SHA512(), job, piece)
        default: return try hex(of: url, with: SHA256(), job, piece)
        }
    }

    private static func hex<Hash: HashFunction>(of url: URL, with start: Hash, _ job: Job?, _ piece: Int) throws -> String {
        guard !url.isFolder, let file = try? FileHandle(forReadingFrom: url) else {
            throw Problem(url.isFolder ? "A folder has no checksum. Choose the files inside it." : "This file could not be opened.")
        }
        defer { try? file.close() }
        let total = max(url.bytes, 1)
        var hash = start, done: Int64 = 0
        while true {
            try job?.check()
            // Each piece is let go of before the next is read.
            let more = try autoreleasepool { () -> Bool in
                let data: Data
                do {
                    data = try file.read(upToCount: piece) ?? Data()
                } catch {
                    throw Problem("This file could not be read to the end.")
                }
                hash.update(data: data)
                done += Int64(data.count)
                return !data.isEmpty
            }
            if !more { break }
            job?.progress(Double(done) / Double(total))
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
