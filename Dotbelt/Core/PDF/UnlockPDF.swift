import Foundation
import PDFKit
import UniformTypeIdentifiers

/// Saves a copy of a locked PDF that opens without its password. The password has to be given.
struct UnlockPDF: EachFileTool {
    let info = ToolInfo(
        id: "unlock-pdf", name: "Remove Password", summary: "Save a copy of a locked PDF with no password.",
        group: .pdf, symbol: "lock.open.fill", words: ["unlock", "decrypt", "open", "unprotect", "locked"]
    )
    let accepts: [UTType] = [.pdf]
    let verb = "Unlock"
    let doing = "Unlocking"
    let options = [
        Option(key: "password", label: "Password", kind: .secret(prompt: "The password the PDF opens with"), start: ""),
    ]

    func make(_ input: URL, _ job: Job) throws -> Output {
        let password = job.settings["password"]
        let locked = PDFDocument(url: input)?.isLocked == true
        if locked, password.isEmpty { throw Problem("Type the password for \(input.lastPathComponent) to unlock it.") }
        // Add Password joins each letter to its accent before it locks, as keyboards do. A password
        // pasted in with them apart is tried that way first.
        let joined = password.precomposedStringWithCanonicalMapping
        let document = try (try? PDFFile.open(input, password: joined)) ?? PDFFile.open(input, password: password)
        let place = job.place(like: input)
        guard locked else {
            try FileManager.default.copyItem(at: input, to: place)
            return Output(source: input, file: place, note: "Was not locked")
        }

        // Saving the opened PDF as it is would lock it again with the same password, so its pages are
        // moved into a new PDF, and its outline with them.
        let open = PDFPages.copy(Array(1...max(document.pageCount, 1)), of: document)
        if let outline = document.outlineRoot { open.outlineRoot = outline }
        try PDFPages.save(open, to: place, for: job)
        guard let made = PDFDocument(url: place), !made.isEncrypted, made.pageCount == document.pageCount else {
            try? FileManager.default.removeItem(at: place)
            throw Problem("\(input.lastPathComponent) could not be unlocked.")
        }
        return Output(source: input, file: place, note: "Unlocked")
    }
}
