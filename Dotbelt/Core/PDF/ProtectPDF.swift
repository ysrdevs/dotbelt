import CoreGraphics
import Foundation
import PDFKit
import UniformTypeIdentifiers

/// Locks a PDF so that it opens only with a password, and says whether it may be printed and copied from.
/// The lock is the strong kind, AES-256, which `PDFLock` writes because macOS cannot.
struct ProtectPDF: EachFileTool {
    let info = ToolInfo(
        id: "protect-pdf", name: "Add Password", summary: "Lock a PDF so it opens only with a password.",
        group: .pdf, symbol: "lock.doc.fill", words: ["protect", "lock", "encrypt", "secure", "private", "restrict"]
    )
    let accepts: [UTType] = [.pdf]
    let verb = "Lock"
    let doing = "Locking"
    let options = [
        Option(
            key: "password", label: "Password", kind: .secret(prompt: "Password to open the PDF"), start: "",
            hint: "Keep it somewhere safe: nothing opens the PDF without it."
        ),
        Option(key: "print", label: "Allow printing", kind: .toggle, start: "yes"),
        Option(key: "copy", label: "Allow copying", kind: .toggle, start: "yes"),
    ]

    /// Makes the owner's password for a PDF with limits on it. Checks give their own, to know what it is.
    var owner: () -> String = { ProtectPDF.hidden() }
    /// Where the lock gets its chance from. Checks give their own, to get the same file twice.
    var chance: () -> any RandomNumberGenerator = { SystemRandomNumberGenerator() }
    /// Handed the locked file before it is proven. Checks spoil it here, to see that a bad one is never kept.
    var meddle: (URL) -> Void = { _ in }

    func make(_ input: URL, _ job: Job) throws -> Output {
        let document = try PDFFile.open(input)
        // The password as keyboards type it: each letter joined to its accent.
        let password = job.settings["password"].precomposedStringWithCanonicalMapping
        guard !password.isEmpty else { throw Problem("Type a password first.") }
        let user = try PDFLock.prepared(password)
        // The standard tidies some characters away or into others, and not every reader does, so a
        // password with one of those in it would open in some readers and not in others.
        guard user == Array(password.utf8.prefix(127)) else {
            throw Problem("A PDF password cannot hold \(ProtectPDF.odd(in: password) { Array($0.utf8) }), which PDF readers do not all read alike. Use plain letters, digits and signs.")
        }
        guard !document.isEncrypted else {
            throw Problem("\(input.lastPathComponent) has limits set by its owner. Use Remove Password on it first, then add yours.")
        }

        // Whoever opens a PDF with its owner's password is free of its limits. With no limits the
        // owner's is the same password, spelled the way the Mac's own reader spells it, which is how a
        // password with an accent or an emoji opens there as well as everywhere else. With limits the
        // owner's has to be a different one, which nobody is told.
        let printing = job.settings.flag("print"), copying = job.settings.flag("copy")
        var owner = PDFLock.macSpelling(password)
        if !printing || !copying {
            guard owner == user else {
                throw Problem("With printing or copying switched off, a PDF password cannot hold \(ProtectPDF.odd(in: password, against: PDFLock.macSpelling)), which the Mac's own reader reads in its own way. Allow both, or use plain letters, digits and signs.")
            }
            owner = try PDFLock.prepared(self.owner())
        }

        // PDFKit saves the PDF plain, in a hidden file beside where the locked one will go, and the
        // lock is put on as that is written out again.
        let plain = job.place("." + input.deletingPathExtension().lastPathComponent + " not yet locked", "pdf")
        let place = job.place(like: input)
        defer { try? FileManager.default.removeItem(at: plain) }
        let saved = PDFPages.watching(document, for: job, to: 0.5) { document.pageCount > 0 && document.write(to: plain, withOptions: [:]) }
        guard saved else { throw Problem("The new PDF could not be saved.") }
        try job.check()
        do {
            var source = chance()
            try PDFLock.lock(plain, to: place, user: user, owner: owner, printing: printing, copying: copying, using: &source) { done in
                try job.check()
                job.progress(0.5 + done / 2)
            }
        } catch is PDFLock.Trouble {
            throw Problem("\(input.lastPathComponent) could not be locked: it is put together in a way this lock cannot read.")
        }

        meddle(place)
        guard ProtectPDF.proves(place, password: password, user: user, pages: document.pageCount, printing: printing, copying: copying) else {
            try? FileManager.default.removeItem(at: place)
            throw Problem("\(input.lastPathComponent) could not be locked with that password.")
        }
        do { try job.check() } catch {
            try? FileManager.default.removeItem(at: place)
            throw error
        }
        return Output(source: input, file: place, note: "Locked")
    }

    /// Whether a new file is locked as it should be. The Mac's own reader must find it locked, open it
    /// with the password as typed, not open it with another or with none, and find every page. And it
    /// must open with the password spelled as the standard has it, within the limits that were set.
    private static func proves(_ place: URL, password: String, user: [UInt8], pages: Int, printing: Bool, copying: Bool) -> Bool {
        guard let made = PDFDocument(url: place), made.isLocked,
              !made.unlock(withPassword: ""), !made.unlock(withPassword: password == "x" ? "y" : "x"),
              made.unlock(withPassword: password), made.pageCount == pages
        else { return false }
        guard let again = CGPDFDocument(place as CFURL), again.isEncrypted, !again.isUnlocked,
              again.unlockWithPassword(user.map { CChar(bitPattern: $0) } + [0])
        else { return false }
        return again.numberOfPages == pages && again.allowsPrinting == printing && again.allowsCopying == copying
    }

    /// The first character of a password that `spelling` does not spell as the standard does, in
    /// quotation marks, to tell the person which one is the trouble.
    private static func odd(in password: String, against spelling: (String) -> [UInt8]) -> String {
        guard let odd = password.first(where: { (try? PDFLock.prepared(String($0))) != spelling(String($0)) }) else {
            return "some of those characters"
        }
        return odd.isWhitespace ? "that kind of space" : "\"\(odd)\""
    }

    /// A password nobody is told: 32 letters and digits.
    static func hidden<Source: RandomNumberGenerator>(using source: inout Source) -> String {
        let letters = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return String((0..<32).map { _ in letters.randomElement(using: &source)! })
    }

    static func hidden() -> String {
        var source = SystemRandomNumberGenerator()
        return hidden(using: &source)
    }
}
