import SwiftUI

/// The disks that can be ejected, which of them are on their way out, and why any stayed.
///
/// For a picture of the screen: with DOTBELT_DEMO=1 the disks are made up, nothing real is read and
/// nothing is ejected. DOTBELT_PICK then names one of them to press Eject on, and DOTBELT_RUN=1
/// presses Eject All. One of the made-up disks is in use and will not go.
final class DisksModel: ObservableObject {
    static let shared = DisksModel()
    static let demo = UninstallModel.demo

    @Published private(set) var disks: [Disks.Disk] = []
    @Published private(set) var reading = false
    /// The disks being ejected at this moment.
    @Published private(set) var leaving: Set<URL> = []
    /// Why each disk that would not eject is still here.
    @Published private(set) var stuck: [URL: String] = [:]
    /// What last went, for the display.
    @Published private(set) var note: String?

    private var watching = false

    /// Reads the list, the first time the page is shown and whenever a disk comes or goes.
    func load() {
        if Self.demo {
            guard !watching else { return }
            watching = true
            disks = DisksDemo.disks
            if let name = ProcessInfo.processInfo.environment["DOTBELT_PICK"], let disk = disks.first(where: { $0.name == name }) { eject(disk) }
            if Trial.presses { ejectAll() }
            return
        }
        if !watching {
            watching = true
            let center = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.load() }
            }
        }
        reading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let found = Disks.list()
            DispatchQueue.main.async {
                self.reading = false
                self.disks = found
                self.stuck = self.stuck.filter { reason in found.contains { $0.url == reason.key } }
            }
        }
    }

    func eject(_ disk: Disks.Disk) {
        send([disk])
    }

    func ejectAll() {
        send(disks)
    }

    /// Ejects these one after another, away from the screen, and then says how it went.
    private func send(_ going: [Disks.Disk]) {
        guard leaving.isEmpty, !going.isEmpty else { return }
        for disk in going { stuck[disk.url] = nil }
        note = nil
        if Self.demo { return settle(going, DisksDemo.refusals(going)) }
        leaving = Set(going.map(\.url))
        DispatchQueue.global(qos: .userInitiated).async {
            let refused = Disks.ejectAll(going)
            DispatchQueue.main.async {
                self.leaving = []
                self.settle(going, Dictionary(uniqueKeysWithValues: refused.map { ($0.disk.url, $0.reason) }))
                self.load()
            }
        }
    }

    private func settle(_ going: [Disks.Disk], _ refused: [URL: String]) {
        for (url, reason) in refused { stuck[url] = reason }
        let gone = going.filter { refused[$0.url] == nil }
        disks.removeAll { disk in gone.contains { $0.url == disk.url } }
        if gone.count == 1 { note = "\(gone[0].name) ejected" } else if gone.count > 1 { note = "\(gone.count) disks ejected" }
    }
}

struct DisksScreen: View {
    @ObservedObject private var model = DisksModel.shared
    private let color = ToolGroup.mac.color

    var body: some View {
        VStack(spacing: 14) {
            DotDisplay(text: headline, color: model.stuck.isEmpty ? (model.disks.isEmpty && model.note == nil ? 0xE8E9EE : color) : Look.bad)
            HStack(spacing: 12) {
                KindTile(title: "Drives", detail: "Plugged in", count: count(.drive), color: color)
                KindTile(title: "Cards", detail: "And discs", count: count(.card) + count(.disc), color: color)
                KindTile(title: "Disk images", detail: "Opened from files", count: count(.image), color: color)
                KindTile(title: "Network", detail: "On other computers", count: count(.network), color: color)
            }
            Group {
                if model.disks.isEmpty { empty } else { list }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .panel()
            HStack(spacing: 10) {
                Text(remark)
                    .font(.system(size: 12, weight: model.stuck.isEmpty ? .regular : .medium))
                    .foregroundStyle(model.stuck.isEmpty ? Ink.secondary : Ink.bad)
                    .lineLimit(2)
                Spacer()
                MainButton(title: model.leaving.isEmpty ? "Eject All" : "Ejecting…", enabled: !model.disks.isEmpty && model.leaving.isEmpty) { model.ejectAll() }
                    .keyboardShortcut(.defaultAction)
            }
            .frame(height: 40)
        }
        .onAppear { model.load() }
        .animation(.easeOut(duration: 0.2), value: model.disks)
        .animation(.easeOut(duration: 0.2), value: model.stuck)
    }

    private func count(_ kind: Disks.Disk.Kind) -> Int {
        model.disks.filter { $0.kind == kind }.count
    }

    private var headline: String {
        let held = model.disks.filter { model.stuck[$0.url] != nil }
        if held.count == 1 {
            let words = "\(held[0].name) is in use"
            return words.count <= 32 ? words : "1 disk is in use"
        }
        if held.count > 1 { return "\(held.count) disks would not eject" }
        if let note = model.note { return note.count <= 32 ? note : "Ejected" }
        if model.disks.isEmpty { return model.reading ? "Looking for disks" : "Nothing to eject" }
        return "\(model.disks.count) \(model.disks.count == 1 ? "disk" : "disks") can be ejected"
    }

    private var remark: String {
        if !model.stuck.isEmpty { return (model.note.map { $0 + ". " } ?? "") + "What is in use stays until it is let go of. Nothing is ever forced out." }
        if model.note != nil { return model.disks.isEmpty ? "It is safe to unplug them now." : "What was ejected is safe to unplug now." }
        return model.disks.isEmpty ? "" : "Ejecting a drive lets go of every volume on it. This Mac's own disk is never listed."
    }

    private var empty: some View {
        VStack(spacing: 0) {
            DotIcon(symbol: "eject.fill", color: color, pitch: 5, glow: 0.35)
                .padding(.bottom, 22)
            Text(model.reading ? "Looking…" : "Nothing to eject")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Ink.primary)
                .padding(.bottom, 10)
            Text("External drives, memory cards, disk images\nand network volumes show up here.")
                .font(.system(size: 11.5))
                .foregroundStyle(Ink.faint)
                .multilineTextAlignment(.center)
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(model.disks) { disk in
                    DiskRow(
                        disk: disk, color: color, leaving: model.leaving.contains(disk.url), reason: model.stuck[disk.url],
                        eject: { model.eject(disk) }
                    )
                }
            }
            .padding(8)
        }
        .scrollIndicators(.never)
    }
}

/// How many disks of one kind there are, in dots.
private struct KindTile: View {
    let title: String
    let detail: String
    let count: Int
    let color: UInt32

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                Heading(text: title)
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(Ink.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 4)
            DotLine(text: String(count), color: count == 0 ? 0x55575E : color, glow: count == 0 ? 0 : 0.62)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .frame(height: 60)
        .panel(radius: 16)
    }
}

/// One disk: what it is, how full it is as a bar of dots, and the button that ejects it. When it
/// would not go, the reason is under its name.
private struct DiskRow: View {
    let disk: Disks.Disk
    let color: UInt32
    let leaving: Bool
    let reason: String?
    let eject: () -> Void
    @State private var hovering = false

    private static let dots = 36

    var body: some View {
        let lit = Disks.lit(disk.full, of: Self.dots)
        HStack(spacing: 14) {
            DotIcon(symbol: symbol, color: reason == nil ? color : Look.bad, pitch: 2, rest: false)
            VStack(alignment: .leading, spacing: 3) {
                Text(disk.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Ink.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let reason {
                    Text(reason)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Ink.bad)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(([disk.title, disk.format, disk.maker].filter { !$0.isEmpty }).joined(separator: " · "))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Ink.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 10)
            if disk.total > 0 {
                DotPicture(spec: DotSpec(
                    columns: Self.dots, rows: 3, pitch: 5, cells: (0..<Self.dots * 3).map { $0 % Self.dots < lit ? 255 : 0 }, color: color, glow: 0.5,
                    rest: true
                ))
                .help("\(Int((disk.full * 100).rounded()))% full")
                VStack(alignment: .trailing, spacing: 3) {
                    Text("\(Bytes.text(disk.used)) of \(Bytes.text(disk.total))")
                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Ink.primary)
                    Text("\(Bytes.text(disk.free)) free")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(Ink.secondary)
                }
                .lineLimit(1)
                .frame(width: 150, alignment: .trailing)
            }
            QuietButton(title: leaving ? "Ejecting…" : (reason == nil ? "Eject" : "Try again"), symbol: leaving ? nil : "eject.fill", height: 30, action: eject)
                .disabled(leaving)
                .frame(width: 112, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .frame(minHeight: 55)
        .opacity(leaving ? 0.5 : 1)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(reason != nil ? Color(hex: Look.bad, opacity: 0.08) : hovering ? Color.white.opacity(0.045) : .clear)
        )
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(hex: Look.bad, opacity: reason == nil ? 0 : 0.35)))
        .onHover { hovering = $0 }
    }

    private var symbol: String {
        switch disk.kind {
        case .drive: return "externaldrive.fill"
        case .card: return "sdcard.fill"
        case .disc, .image: return "opticaldisc.fill"
        case .network: return "network"
        }
    }
}

/// Made-up disks for DOTBELT_DEMO. None of these places exist, and nothing is done to any disk.
enum DisksDemo {
    /// The made-up disk that is in use, and by what.
    static let held = "Backups"

    static var disks: [Disks.Disk] {
        func disk(_ name: String, _ kind: Disks.Disk.Kind, _ title: String, _ format: String, _ maker: String, total: Int64, used: Int64) -> Disks.Disk {
            Disks.Disk(
                url: URL(fileURLWithPath: "/Volumes/Dotbelt Demo/\(name)", isDirectory: true), name: name, kind: kind, title: title, format: format,
                maker: maker, total: total, free: total - used
            )
        }
        return [
            disk(held, .drive, "External drive", "APFS", "Kestrel Dock 4", total: 4_000_787_030_016, used: 3_518_437_208_064),
            disk("Field Recordings", .drive, "USB drive", "ExFAT", "Harrow T9", total: 2_000_398_934_016, used: 1_310_720_000_000),
            disk("CAMERA 64", .card, "Memory card", "ExFAT", "", total: 63_864_569_856, used: 41_204_113_408),
            disk("Pixelbarn 4.2", .image, "Disk image", "Mac OS Extended", "", total: 312_475_648, used: 268_435_456),
            disk("studio", .network, "Network volume", "SMB", "attic.local", total: 7_999_999_967_232, used: 5_102_436_106_240),
        ]
    }

    /// What ejecting these would have met with: the one in use says so, the rest go.
    static func refusals(_ going: [Disks.Disk]) -> [URL: String] {
        Dictionary(uniqueKeysWithValues: going.filter { $0.name == held }.map {
            ($0.url, "\($0.name) is in use by Podlark. Close what it has open there, then eject again.")
        })
    }
}
