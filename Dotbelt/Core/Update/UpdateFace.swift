import Foundation

/// What the update card says and offers at one moment. The window draws this and nothing else, so the checks
/// can read the card without a window.
struct UpdateFace: Equatable {
    enum Button: String {
        case install = "Install and Relaunch"
        case later = "Later"
        case skip = "Skip This Version"
        case cancel = "Cancel"
        case restart = "Restart Now"
        case openImage = "Open Disk Image"
        case close = "Close"
        case done = "Done"
        case again = "Try Again"
        case page = "Release Page"
    }

    var title = ""
    var sub = ""
    /// A further sentence under the bar: what happens next, or why something failed.
    var message = ""
    /// True when `message` says what went wrong.
    var failed = false
    /// What is new, as the release wrote it. Empty when there is nothing to show.
    var notes = ""
    /// How far along the download is, while there is one to show.
    var bar: Double?
    /// The one bright button, then the plain ones beside it, then the one set apart as words alone.
    var main: Button?
    var others: [Button] = []
    var aside: Button?
    /// The SF Symbol drawn in dots beside the words.
    var symbol = "arrow.down.circle"

    var buttons: [Button] { (main.map { [$0] } ?? []) + others + (aside.map { [$0] } ?? []) }
    var percent: String { bar.map { "\(Int(($0 * 100).rounded(.down)))%" } ?? "" }
}

extension UpdateModel {
    var face: UpdateFace {
        let name = Look.name
        let version = release?.version ?? ""
        let named = "\(name) \(version)"
        let size = release?.size.map { " · " + Bytes.text($0) } ?? ""
        let have = "You have \(running)\(size)"
        let notes = release?.notes ?? ""
        var face = UpdateFace()
        switch phase {
        case .idle, .checking:
            face.title = "Looking for a new version…"
            face.sub = "This is \(name) \(running)."
            face.others = [.close]
            face.symbol = "arrow.triangle.2.circlepath"
        case .current:
            face.title = "\(name) is up to date"
            face.sub = "\(name) \(running) is the newest version."
            face.main = .done
            face.symbol = "checkmark.circle"
        case .available:
            face.title = "\(named) is out"
            face.sub = have
            face.notes = notes
            face.main = .install
            face.others = [.later]
            face.aside = .skip
        case .downloading(let fraction):
            face.title = "Downloading \(named)"
            face.sub = have
            face.notes = notes
            face.bar = min(max(fraction, 0), 1)
            face.others = [.cancel]
        case .verifying:
            face.title = "Checking \(named)"
            face.sub = "Making sure it is \(name), signed by its developer and checked by Apple."
            face.notes = notes
            face.bar = 1
            face.others = [.cancel]
        case .ready(let why):
            face.title = "\(named) is ready"
            face.sub = why
            face.message = "It goes in as soon as that is over, or the next time you quit \(name)."
            face.main = .restart
            face.others = [.later]
            face.symbol = "checkmark.circle"
        case .restarting:
            face.title = "Restarting"
            face.sub = "\(named) is in place."
            face.symbol = "checkmark.circle"
        case .byHand(let why):
            face.title = "\(named) is downloaded"
            face.sub = "This copy cannot replace itself: \(why)."
            face.message = "Open the disk image and drag \(name) to Applications."
            face.main = .openImage
            face.others = [.close]
        case .failed(let why):
            face.message = why
            face.failed = true
            face.main = .again
            face.others = [.close]
            face.symbol = "exclamationmark.triangle"
            if release != nil {
                face.title = "\(named) was not installed"
                face.sub = have
                face.aside = .page
            } else {
                face.title = "Could not look for a new version"
                face.sub = "This is \(name) \(running)."
            }
        }
        return face
    }

    /// Does what a button of the card is for. Putting the card away (Later, Close, Done) is the window's part.
    func press(_ button: UpdateFace.Button) {
        guard face.buttons.contains(button) else { return }
        switch button {
        case .install: install()
        case .cancel: cancel()
        case .restart: restartNow()
        case .openImage: openImage()
        case .page: openPage()
        case .skip: skip()
        case .again: if release != nil { install() } else { check() }
        case .later, .close, .done: break
        }
    }
}
