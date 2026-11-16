import Foundation
import PDFKit
import UniformTypeIdentifiers

/// Locks a PDF so that it opens only with a password, and says whether it may be printed and copied from.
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
            hint: "Keep it somewhere safe. This is the older kind of PDF lock that macOS makes: it keeps most people out, not a determined one."
        ),
        Option(key: "print", label: "Allow printing", kind: .toggle, start: "yes"),
        Option(key: "copy", label: "Allow copying", kind: .toggle, start: "yes"),
    ]

    /// Makes the owner's password for a PDF with limits on it. Checks give their own, to know what it is.
    var owner: () -> String = { ProtectPDF.hidden() }

    func make(_ input: URL, _ job: Job) throws -> Output {
        let document = try PDFFile.open(input)
        let password = job.settings["password"]
        guard !password.isEmpty else { throw Problem("Type a password first.") }
        // PDFKit quietly saves with no lock at all when the password has anything but plain characters.
        if let odd = password.first(where: { !$0.isASCII }) {
            throw Problem("A PDF password cannot hold \"\(odd)\". Use plain letters, digits and signs.")
        }

        var how: [PDFDocumentWriteOption: Any] = [.userPasswordOption: password, .ownerPasswordOption: password]
        let printing = job.settings.flag("print"), copying = job.settings.flag("copy")
        if !printing || !copying {
            var allowed: [PDFAccessPermissions] = [.allowsDocumentChanges, .allowsDocumentAssembly, .allowsContentAccessibility, .allowsCommenting, .allowsFormFieldEntry]
            if printing { allowed += [.allowsLowQualityPrinting, .allowsHighQualityPrinting] }
            if copying { allowed.append(.allowsContentCopying) }
            how[.accessPermissionsOption] = allowed.reduce(0) { $0 | $1.rawValue }
            // Whoever opens a PDF with its owner's password is free of its limits, so the owner's has
            // to be a different one, which nobody is told.
            how[.ownerPasswordOption] = owner()
        }

        let place = job.place(like: input)
        try PDFPages.save(document, to: place, how, for: job)
        guard let made = PDFDocument(url: place), made.isLocked, made.unlock(withPassword: password) else {
            try? FileManager.default.removeItem(at: place)
            throw Problem("\(input.lastPathComponent) could not be locked with that password.")
        }
        return Output(source: input, file: place, note: "Locked")
    }

    /// A password nobody is told: 32 letters and digits, the most a PDF takes.
    static func hidden<Source: RandomNumberGenerator>(using source: inout Source) -> String {
        let letters = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return String((0..<32).map { _ in letters.randomElement(using: &source)! })
    }

    static func hidden() -> String {
        var source = SystemRandomNumberGenerator()
        return hidden(using: &source)
    }
}
