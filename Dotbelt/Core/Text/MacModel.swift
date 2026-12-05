import Foundation
import FoundationModels

/// The language model that comes with macOS, which the tools that write for you work with. It runs
/// on this Mac alone: what it is given is sent nowhere, and nothing is fetched to make it work.
/// Where it is missing or switched off, `missing` says so in a sentence.
enum MacModel {
    /// Thrown when a text is more than the model can take in at once.
    struct TooLong: Error {}

    /// Why the model cannot be used on this Mac, in a sentence. Nil when it can.
    static var missing: String? {
        guard #available(macOS 26, *) else { return "This needs the language model that comes with macOS 26 or later." }
        switch SystemLanguageModel.default.availability {
        case .available:
            return nil
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible: return "This Mac cannot run Apple Intelligence, which this tool works with."
            case .appleIntelligenceNotEnabled:
                return "Apple Intelligence is switched off. Turn it on in System Settings, under Apple Intelligence & Siri, and try again."
            case .modelNotReady: return notReady
            @unknown default: return "The language model on this Mac cannot be used just now."
            }
        }
    }

    /// How much the model can hold at once: what it is told, what it is given and what it writes
    /// back, all together. It is counted in the pieces of words the model reads by.
    static var room: Int {
        if #available(macOS 26, *) { return SystemLanguageModel.default.contextSize }
        return 4096
    }

    /// About how many of those pieces a text comes to. A guess on the safe side: English runs to a
    /// piece for every three or four letters, Russian or Arabic to one for every two, and Chinese or
    /// Japanese to nearly one for every character.
    static func size(of text: String) -> Int {
        var plain = 0, other = 0, wide = 0
        for letter in text.unicodeScalars {
            if letter.value < 0x250 { plain += 1 } else if MacModel.isWide(letter) { wide += 1 } else { other += 1 }
        }
        return plain / 3 + other * 3 / 5 + wide + 1
    }

    /// Whether a character is one of the wide ones of Chinese, Japanese and Korean.
    static func isWide(_ letter: Unicode.Scalar) -> Bool {
        (0x2E80...0xA4CF).contains(letter.value) || (0xAC00...0xD7AF).contains(letter.value)
            || (0xF900...0xFAFF).contains(letter.value) || (0xFF00...0xFF60).contains(letter.value) || letter.value >= 0x20000
    }

    /// What the model writes when it has been told `rules` and is given `text`. It is asked for its
    /// likeliest words every time, not for a roll of the dice, so the same text gets the same answer.
    /// `most` is the most it may write, in its own pieces of words: at that it stops, even in the
    /// middle of a sentence.
    static func answer(to text: String, rules: String, most: Int? = nil, stopped: @escaping () -> Bool = { false }) throws -> String {
        if let missing { throw Problem(missing) }
        guard #available(macOS 26, *) else { throw Problem(failed) }
        do {
            return try Slow.wait(stopped: stopped) {
                // Rewriting what a person hands over is what the looser of the model's two guards is
                // for: a news story about a crime can still be made shorter.
                let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
                let session = LanguageModelSession(model: model, instructions: rules)
                return try await session.respond(to: text, options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: most)).content
            }
        } catch {
            throw problem(error)
        }
    }

    private static let notReady = "Apple Intelligence is still getting ready on this Mac. Try again in a while."
    private static let failed = "The Mac's language model could not finish. Try again."

    /// The model's own failures in words a person can read.
    @available(macOS 26, *)
    private static func problem(_ error: Error) -> Error {
        if error is Stopped || error is Problem { return error }
        if error is CancellationError { return Stopped() }
        let unwilling = "The Mac's language model would not work on this text."
        let foreign = "The Mac's language model cannot read the language this is written in."
        let busy = "The Mac's language model is busy. Try again in a moment."
        if #available(macOS 27, *), let error = error as? LanguageModelError {
            switch error {
            case .contextSizeExceeded: return TooLong()
            case .guardrailViolation, .refusal: return Problem(unwilling)
            case .unsupportedLanguageOrLocale: return Problem(foreign)
            case .rateLimited, .timeout: return Problem(busy)
            default: return Problem(failed)
            }
        }
        if let error = error as? LanguageModelSession.GenerationError {
            switch error {
            case .exceededContextWindowSize: return TooLong()
            case .guardrailViolation, .refusal: return Problem(unwilling)
            case .unsupportedLanguageOrLocale: return Problem(foreign)
            case .rateLimited, .concurrentRequests: return Problem(busy)
            case .assetsUnavailable: return Problem(notReady)
            default: return Problem(failed)
            }
        }
        return Problem(failed)
    }
}

/// Waiting for the Mac's own slow services in a way that can be given up.
enum Slow {
    private final class Box<T>: @unchecked Sendable {
        var result: Result<T, Error>?
    }

    /// Runs work that is written with async and waits for it to end, looking every so often at
    /// whether it has been stopped. Stopped, the work is told to give up and `Stopped` is thrown at
    /// once, without waiting for it to do so.
    ///
    /// Unlike `Wait.on`, this may be called on the main thread, as the checks and the command line
    /// do. The main thread's own queue is kept turning there meanwhile: the Mac's translator will
    /// not begin without it.
    static func wait<T>(stopped: @escaping () -> Bool = { false }, _ work: @escaping () async throws -> T) throws -> T {
        let box = Box<T>(), done = DispatchSemaphore(value: 0)
        let task = Task.detached {
            do { box.result = .success(try await work()) } catch { box.result = .failure(error) }
            done.signal()
        }
        let main = Thread.isMainThread
        while done.wait(timeout: .now() + .milliseconds(main ? 4 : 40)) == .timedOut {
            if main { RunLoop.main.run(mode: .default, before: Date()) }
            if stopped() {
                task.cancel()
                throw Stopped()
            }
        }
        return try box.result!.get()
    }
}

/// A tool that takes a while can be asked again before it has answered: its button pressed twice, or
/// a setting changed. Each run takes a turn here, and a run whose turn has passed gives up at its
/// next chance. So two answers are never worked out at once, and only the newest is ever given.
final class Turns: @unchecked Sendable {
    private let lock = NSLock()
    private var latest = 0

    /// Starts a turn, which ends the one before. What comes back says whether this turn has passed.
    func take() -> () -> Bool {
        lock.lock()
        latest += 1
        let mine = latest
        lock.unlock()
        return { [self] in
            lock.lock()
            defer { lock.unlock() }
            return latest != mine
        }
    }
}
