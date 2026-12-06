import AppKit
import Combine

/// New versions, as the window sees them: whether the card is on the first page, and what stands in the way
/// of a restart. The asking, the download and the check of it are `UpdateModel`'s, in `Core/Update`.
///
/// The app looks once a day while that is on in Settings. A trial run (DOTBELT_SHOT) never looks, and neither
/// does the program started as a command or as the server for AI apps: both end before the app begins.
final class Updates: ObservableObject {
    static let shared = Updates()

    let model = UpdateModel()
    /// Whether the card is on the first page.
    @Published private(set) var shown = false
    /// True when the card is there because somebody asked for it. It then says whatever the answer is, and
    /// stays in view while tools are searched for.
    @Published private(set) var asked = false
    /// Whether long notes are shown whole.
    @Published var unfolded = false

    /// Brings the window to the front.
    var bringUp: () -> Void = {}

    private weak var state: AppState?
    private var watching: AnyCancellable?
    /// True while Check Now in Settings waits for its answer, which Settings itself shows.
    private var fromSettings = false
    private var notes: (text: String, blocks: [UpdateNotes.Block]) = ("", [])

    /// Called once at launch.
    func start(_ state: AppState) {
        guard self.state == nil else { return }
        self.state = state
        model.present = { [weak self] quietly in self?.show(quietly: quietly) }
        model.blocker = { [weak self] in self?.whyNotRestart() }
        // Restart Now ends what a quit would end: a recording is finished off first, so that its file plays.
        model.settle = { proceed in
            RecordModel.shared.finish { RecordAudioModel.shared.finish { proceed() } }
        }
        model.restart = { app in
            UpdateInstaller.relaunch(app)
            // Long enough for the card to say what is happening.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { NSApp.terminate(nil) }
        }
        model.open = { url in
            if !UpdateModel.trial { NSWorkspace.shared.open(url) }
        }
        watching = model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.changed() }

        if UpdateModel.demo != nil {
            // A made-up state asked for by hand is there to be looked at.
            asked = true
            shown = true
        } else if UpdateModel.trial {
            // A trial run does not look by itself. Given a feed in a file, it reads that at once, and the
            // picture waits for the answer.
            if UpdateFeed.override?.isFileURL == true {
                Trial.busy = true
                model.check()
            }
        } else {
            model.start()
        }
    }

    /// Check for Updates…, from a menu: goes to the first page and shows the answer whatever it is. A version
    /// already known and waiting is shown as it stands.
    func check() {
        reveal()
        if !model.waiting, !model.busy { model.check() }
    }

    /// Check Now, in Settings: the answer is shown there, and a newer version waits on the first page.
    func checkFromSettings() {
        fromSettings = true
        model.check()
    }

    /// Goes to the first page with the card on it.
    func reveal() {
        asked = true
        shown = true
        state?.showSettings(false)
        if state?.open != nil { state?.show(nil) }
        bringUp()
    }

    /// Later, Close and Done: the card goes away. A version that waits is still there to be asked for.
    func putAway() {
        shown = false
        asked = false
        unfolded = false
    }

    /// Does what a button of the card is for.
    func press(_ button: UpdateFace.Button) {
        model.press(button)
        switch button {
        case .later, .close, .done, .skip: putAway()
        default: break
        }
    }

    /// The notes of the waiting version, read into pieces once.
    func blocks(_ text: String) -> [UpdateNotes.Block] {
        if notes.text != text { notes = (text, UpdateNotes.blocks(text)) }
        return notes.blocks
    }

    private func show(quietly: Bool) {
        if fromSettings {
            // Settings says what was found. Only a newer version is worth a card.
            if model.waiting { shown = true }
            return
        }
        if !quietly { asked = true }
        shown = true
    }

    private func changed() {
        if model.phase != .checking { fromSettings = false }
        // A card nobody asked for has nothing left to say once no newer version waits.
        if shown, !asked, !model.waiting { putAway() }
        if UpdateModel.trial, UpdateFeed.override != nil {
            switch model.phase {
            case .checking, .downloading, .verifying, .restarting: Trial.busy = true
            default: Trial.busy = false
            }
        }
    }

    /// Why the app should not restart this moment, or nil when nothing would be cut short.
    private func whyNotRestart() -> String? {
        if let tool = state?.working { return "\(tool.info.name) is still working." }
        if RecordModel.shared.isRecording || RecordModel.shared.phase == .saving { return "The screen is being recorded." }
        if RecordAudioModel.shared.phase == .recording || RecordAudioModel.shared.phase == .saving { return "Sound is being recorded." }
        if Awake.shared.on { return "Keep Awake is on." }
        if Countdown.shared.counting { return "Focus Timer is counting." }
        return nil
    }
}
