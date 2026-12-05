import AppKit
import DiskArbitration

/// The disks that can be ejected from this Mac, and ejecting them: external drives, memory cards,
/// disk images and network volumes. The startup disk and the Mac's own internal volumes are never
/// among them. The list comes from the system; only a disk that is handed over is ever ejected.
enum Disks {
    static let info = ToolInfo(
        id: "eject-disks", name: "Eject Disks", summary: "Eject drives, cards and disk images, one or all.",
        group: .mac, symbol: "eject.fill",
        words: ["unmount", "external", "usb", "drive", "volume", "sd card", "memory card", "disk image", "dmg", "network", "remove", "safely"]
    )

    /// One disk as the Finder shows it: a volume with a name.
    struct Disk: Identifiable, Hashable {
        enum Kind: Int { case drive, card, disc, image, network }

        /// Where it is joined on to the Mac's files.
        let url: URL
        var name: String
        var kind: Kind
        /// What it is in a word or two: "USB drive", "Memory card", "Disk image".
        var title: String
        /// How it is laid out, as macOS calls it: "APFS", "ExFAT".
        var format = ""
        /// The maker's name for a drive, or the server a network volume is on. Empty when there is none.
        var maker = ""
        var total: Int64 = 0
        var free: Int64 = 0

        var id: URL { url }
        var used: Int64 { max(total - free, 0) }
        /// How full it is, from 0 to 1.
        var full: Double { total > 0 ? min(Double(used) / Double(total), 1) : 0 }
    }

    private static let keys: [URLResourceKey] = [
        .isVolumeKey, .volumeNameKey, .volumeIsInternalKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsLocalKey,
        .volumeIsRootFileSystemKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeLocalizedFormatDescriptionKey,
        .volumeURLForRemountingKey,
    ]

    /// Every disk that can be ejected, drives first. The Finder hides some volumes, such as the
    /// disk images Xcode keeps its simulators on; those are left out unless `hidden` is true.
    static func list(hidden: Bool = false) -> [Disk] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: hidden ? [] : [.skipHiddenVolumes]) ?? []
        return urls.compactMap(read).sorted {
            $0.kind != $1.kind ? $0.kind.rawValue < $1.kind.rawValue : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// What the system says about the volume at `url`, if it is one that can be ejected. Nil for
    /// the startup disk, for the Mac's own internal volumes, for anything whose place is not known,
    /// and for a folder that is not a disk at all.
    static func read(_ url: URL) -> Disk? {
        var url = url
        url.removeAllCachedResourceValues()
        guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isVolume == true, values.volumeIsRootFileSystem != true,
              url.path != "/", !url.path.hasPrefix("/System/")
        else { return nil }
        var status = statfs()
        guard statfs(url.path, &status) == 0 else { return nil }
        let system = withUnsafeBytes(of: &status.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let name = values.volumeName ?? url.lastPathComponent
        var disk = Disk(url: url, name: name, kind: .drive, title: "External drive")
        disk.format = values.volumeLocalizedFormatDescription ?? ""
        disk.total = Int64(values.volumeTotalCapacity ?? 0)
        disk.free = Int64(values.volumeAvailableCapacity ?? 0)

        if values.volumeIsLocal == false {
            // Folders that macOS fills in by itself when they are opened are not disks.
            guard system != "autofs" else { return nil }
            disk.kind = .network
            disk.title = "Network volume"
            disk.maker = values.volumeURLForRemounting?.host ?? ""
            return disk
        }

        // A disk has something behind it that DiskArbitration knows of. The rest are made up by the system.
        guard let session = DASessionCreate(kCFAllocatorDefault), let entry = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL),
              let facts = DADiskCopyDescription(entry) as? [String: Any], facts[kDADiskDescriptionMediaBSDNameKey as String] != nil
        else { return nil }
        let loose = values.volumeIsEjectable == true || values.volumeIsRemovable == true
        let inside = values.volumeIsInternal ?? (facts[kDADiskDescriptionDeviceInternalKey as String] as? Bool)
        // Fixed inside the Mac: never. Outside it, or something that comes out of it: yes.
        guard loose || inside == false else { return nil }

        let link = facts[kDADiskDescriptionDeviceProtocolKey as String] as? String ?? ""
        let model = (facts[kDADiskDescriptionDeviceModelKey as String] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let vendor = (facts[kDADiskDescriptionDeviceVendorKey as String] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let media = facts[kDADiskDescriptionMediaKindKey as String] as? String ?? ""
        if link == "Virtual Interface" || model == "Disk Image" {
            disk.kind = .image
            disk.title = "Disk image"
        } else if ["IOCDMedia", "IODVDMedia", "IOBDMedia"].contains(media) {
            disk.kind = .disc
            disk.title = "Disc"
        } else if link == "Secure Digital" || isCardReader(vendor + " " + model) {
            disk.kind = .card
            disk.title = "Memory card"
        } else {
            disk.title = link == "USB" ? "USB drive" : "External drive"
            disk.maker = [vendor, model].filter { !$0.isEmpty }.joined(separator: " ")
        }
        return disk
    }

    /// Whether a drive's own name says it is a reader of memory cards.
    static func isCardReader(_ model: String) -> Bool {
        let words = model.lowercased()
        return ["card reader", "cardreader", "sd/mmc", "sdxc", "sdhc", "microsd", "compactflash", "cfexpress", "sd card", "multi-card"].contains { words.contains($0) }
    }

    /// Ejects one disk and waits for it: every volume of the drive it is on is let go, as the
    /// Finder does. Throws a `Problem` that says why when it will not go, and which app is using
    /// it where macOS tells. What is handed over is looked at afresh first, so nothing that is not
    /// an ejectable disk is ever touched.
    static func eject(_ disk: Disk) throws {
        guard let now = read(URL(fileURLWithPath: disk.url.path, isDirectory: true)) else {
            throw Problem(isMounted(disk.url) ? "\(disk.name) is not a disk that can be ejected." : "\(disk.name) is no longer connected.")
        }
        let done = DispatchSemaphore(value: 0)
        let answer = Answer()
        // macOS answers on a thread of its own, so waiting here is safe on any thread.
        FileManager.default.unmountVolume(at: now.url, options: [.allPartitionsAndEjectDisk, .withoutUI]) { error in
            answer.error = error
            done.signal()
        }
        done.wait()
        if let error = answer.error { throw Problem(reason(error, for: now.name)) }
    }

    /// Ejects each of these in turn and gives back those that would not go, with the reason. A
    /// disk that has already gone with another volume of its drive counts as ejected.
    static func ejectAll(_ disks: [Disk]) -> [(disk: Disk, reason: String)] {
        var stuck: [(disk: Disk, reason: String)] = []
        for disk in disks where isMounted(disk.url) {
            do { try eject(disk) } catch { stuck.append((disk, error.localizedDescription)) }
        }
        return stuck
    }

    /// Whether there is a disk joined on at this place now.
    static func isMounted(_ url: URL) -> Bool {
        var fresh = URL(fileURLWithPath: url.path, isDirectory: true)
        fresh.removeAllCachedResourceValues()
        return (try? fresh.resourceValues(forKeys: [.isVolumeKey]).isVolume) == true
    }

    private final class Answer: @unchecked Sendable {
        var error: Error?
    }

    /// Why a disk would not eject, in plain words. macOS names the program that has something open
    /// on it when it knows.
    static func reason(_ error: Error, for name: String) -> String {
        let error = error as NSError
        if let user = (error.userInfo[NSFileManagerUnmountDissentingProcessIdentifierErrorKey] as? NSNumber)?.int32Value, user > 0 {
            return "\(name) is in use by \(program(user)). Close what it has open there, then eject again."
        }
        let cause = (error.userInfo[NSUnderlyingErrorKey] as? NSError)?.code ?? 0
        // "Busy", as the kernel and as DiskArbitration say it.
        if [0xC010, 0xF8DA_0002].contains(UInt32(truncatingIfNeeded: cause)) {
            return "\(name) is in use. Close what is open on it, then eject again."
        }
        return "\(name) could not be ejected. macOS did not say why."
    }

    /// What a running program is called: an app by its name, anything else by its own name and
    /// the app it was started from, such as "zsh in Terminal". The parts of macOS that most often
    /// hold a disk are called what people know them as.
    static func program(_ pid: pid_t) -> String {
        if let app = NSRunningApplication(processIdentifier: pid)?.localizedName, !app.isEmpty { return app }
        guard let own = facts(pid) else { return "another program" }
        if let known = ["mds": "Spotlight", "mds_stores": "Spotlight", "mdworker": "Spotlight", "mdworker_shared": "Spotlight", "backupd": "Time Machine", "quicklookd": "Quick Look"][own.name] {
            return known
        }
        var parent = own.parent
        for _ in 0..<16 where parent > 1 {
            if let app = NSRunningApplication(processIdentifier: parent), app.activationPolicy == .regular, let title = app.localizedName, !title.isEmpty {
                return "\(own.name) in \(title)"
            }
            guard let next = facts(parent) else { break }
            parent = next.parent
        }
        return own.name
    }

    /// The name of a running program and the program that started it, whoever it belongs to.
    private static func facts(_ pid: pid_t) -> (name: String, parent: pid_t)? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.size
        var query = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&query, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let short = withUnsafeBytes(of: &info.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        // The short name is cut at sixteen letters. The whole one can be had for the person's own programs.
        var buffer = [CChar](repeating: 0, count: 256)
        let whole = proc_name(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : short
        return whole.isEmpty ? nil : (whole, info.kp_eproc.e_ppid)
    }

    /// How many dots of a bar of `dots` are lit for a disk this full. Anything on the disk at all
    /// lights one, and only a disk with no room left lights the last.
    static func lit(_ full: Double, of dots: Int) -> Int {
        guard full > 0, dots > 0 else { return 0 }
        return full >= 1 ? dots : min(max(Int((full * Double(dots)).rounded()), 1), dots - 1)
    }
}
