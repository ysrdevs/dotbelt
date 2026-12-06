import CoreAudio
import CoreMediaIO
import Foundation

/// Who has a microphone or a camera open right now, as far as macOS tells an ordinary app.
///
/// For microphones it tells a good deal: every program with sound coming in, and from which device.
/// For cameras it tells only that one is switched on, never by whom. Reading either opens nothing and
/// macOS asks no question about it.
enum InUse {
    /// A program with sound coming in to it.
    struct Listener: Equatable {
        let pid: pid_t
        /// Its identifier, such as "com.example.podlark". Empty when it has none.
        var bundle = ""
    }

    /// A camera that is switched on.
    struct Camera: Equatable {
        /// What macOS calls it, which is also what AVFoundation calls it.
        let id: String
        let name: String
    }

    /// What the Mac says at one moment.
    struct Reading: Equatable {
        /// The programs with a microphone open. Nil when this version of macOS does not say.
        var listeners: [Listener]? = []
        /// The cameras that are switched on, in this app or any other.
        var cameras: [Camera] = []
    }

    /// What the page shows.
    struct Report: Equatable {
        enum Sight: Equatable {
            /// No camera is on.
            case off
            /// The only camera that is on is the one this app is showing.
            case here
            /// A camera is on that this app is not showing.
            case elsewhere
        }

        /// The apps with a microphone open, by name, this one left out. Nil when macOS does not say.
        var microphone: [String]? = []
        var camera = Sight.off

        /// The line beside "Microphone".
        var hearing: String {
            guard let microphone else { return "This macOS does not say" }
            switch microphone.count {
            case 0: return "Not in use"
            case 1...3: return microphone.joined(separator: ", ")
            default: return microphone.prefix(2).joined(separator: ", ") + " and \(microphone.count - 2) more"
            }
        }

        /// The line beside "Camera".
        var seeing: String {
            switch camera {
            case .off: return "Not in use"
            case .here: return "In use by this check"
            case .elsewhere: return "In use by another app"
            }
        }

        /// True when another app has a microphone or a camera.
        var busy: Bool { microphone?.isEmpty == false || camera == .elsewhere }
    }

    /// What macOS cannot tell, said once under the two lines.
    static let limit = "macOS names the apps using a microphone. For a camera it only says that one is on, not which app."

    /// Turns a reading into what the page shows. `own` is this app, which is left out of the names;
    /// `showing` is the camera this app has on itself, if any; `path` says where a program is on disk.
    static func report(_ reading: Reading, own: pid_t = getpid(), showing: String? = nil, path: (pid_t) -> String? = InUse.path) -> Report {
        let others = reading.cameras.filter { $0.id != showing }
        return Report(
            microphone: reading.listeners.map { names($0, own: own, path: path) },
            camera: !others.isEmpty ? .elsewhere : (reading.cameras.isEmpty ? .off : .here)
        )
    }

    /// The names of the apps behind these programs: each once, in order, without this app.
    static func names(_ listeners: [Listener], own: pid_t = getpid(), path: (pid_t) -> String? = InUse.path) -> [String] {
        var names: [String] = []
        for listener in listeners where listener.pid != own {
            let name = name(of: listener, path: path(listener.pid))
            if !name.isEmpty, !names.contains(name) { names.append(name) }
        }
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Parts of macOS that listen on behalf of something with a plainer name.
    private static let known = [
        "corespeechd": "Siri", "assistantd": "Siri", "avconferenced": "FaceTime", "callservicesd": "FaceTime",
        "com.apple.WebKit.GPU": "A web page",
    ]

    /// What to call a program: the app it is part of when it sits inside one, a plain name for the
    /// parts of macOS that are known, and otherwise its own name.
    static func name(of listener: Listener, path: String?) -> String {
        if let path {
            let last = (path as NSString).lastPathComponent
            if let plain = known[last] { return plain }
            if let app = app(inPath: path) { return app }
            if let plain = known[listener.bundle] { return plain }
            return last
        }
        if let plain = known[listener.bundle] { return plain }
        // No place on disk is known: the last word of its identifier is the best there is.
        return listener.bundle.split(separator: ".").last.map(String.init) ?? ""
    }

    /// The app a file is inside, by the outermost folder ending in ".app": a browser's helper, deep
    /// inside the browser, is the browser.
    static func app(inPath path: String) -> String? {
        for part in path.split(separator: "/") where part.lowercased().hasSuffix(".app") && part.count > 4 {
            return String(part.dropLast(4))
        }
        return nil
    }

    /// Where a running program is on disk.
    static func path(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(cString: buffer) : nil
    }

    // MARK: Asking the Mac

    /// Asks the Mac. Nothing is opened or switched on by asking.
    static func read() -> Reading {
        Reading(listeners: listeners(), cameras: cameras())
    }

    /// Every program with sound coming in. Nil when macOS has no such list (before 14.2).
    static func listeners() -> [Listener]? {
        guard let programs = objects(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList) else { return nil }
        var found: [Listener] = []
        for program in programs where number(program, kAudioProcessPropertyIsRunningInput) ?? 0 != 0 {
            guard let pid = number(program, kAudioProcessPropertyPID).map({ pid_t(bitPattern: $0) }), pid > 0 else { continue }
            found.append(Listener(pid: pid, bundle: text(program, kAudioProcessPropertyBundleID) ?? ""))
        }
        return found
    }

    private static func spot(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID]? {
        var address = spot(selector), size: UInt32 = 0
        guard AudioObjectHasProperty(object, &address), AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr else { return nil }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        guard count > 0 else { return [] }
        var list = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &list) == noErr else { return nil }
        return Array(list.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func number(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = spot(selector), size = UInt32(MemoryLayout<UInt32>.size), value: UInt32 = 0
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func text(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = spot(selector), size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    /// The cameras that are switched on at this moment, by whichever app.
    static func cameras() -> [Camera] {
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var address = cameraSpot(kCMIOHardwarePropertyDevices), size: UInt32 = 0, used: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &devices) == noErr else { return [] }
        var found: [Camera] = []
        for device in devices.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size) {
            var address = cameraSpot(kCMIODevicePropertyDeviceIsRunningSomewhere), on: UInt32 = 0, used: UInt32 = 0
            guard CMIOObjectGetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &on) == noErr, on != 0 else { continue }
            found.append(Camera(id: cameraText(device, kCMIODevicePropertyDeviceUID) ?? "", name: cameraText(device, kCMIOObjectPropertyName) ?? "Camera"))
        }
        return found
    }

    private static func cameraSpot(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(selector), mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
    }

    private static func cameraText(_ device: CMIOObjectID, _ selector: Int) -> String? {
        var address = cameraSpot(selector), used: UInt32 = 0
        var value: Unmanaged<CFString>?
        guard CMIOObjectGetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Unmanaged<CFString>?>.size), &used, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}
