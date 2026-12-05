// Works out the dots of every tool's icon and writes them into Dotbelt/Core/Kit/DotIcons.swift, so that
// the app need not draw each symbol when it opens, and an icon looks the same on every version of macOS.
// Run it after adding a tool or changing a tool's symbol; the checks say when it is needed.
//
//   swiftc -O -j16 $(find Dotbelt/Core -name '*.swift') Tools/bake/main.swift -o /tmp/dotbelt-bake && /tmp/dotbelt-bake

import AppKit

let place = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Dotbelt/Core/Kit/DotIcons.swift")
var lines: [String] = []
var missing: [String] = []
for name in Set(Catalog.all.map(\.info.symbol)).sorted() {
    let cells = DotArt.sample(name, size: DotIcons.size)
    if cells.contains(where: { $0 > 0 }) {
        lines.append("        \"\(name)\": \"\(Data(cells).base64EncodedString())\",")
    } else {
        missing.append(name)
    }
}

let file = """
// Made by Tools/bake. Do not change it by hand: run that again after adding a tool or changing a symbol.

import Foundation

/// The dots of every tool's icon, worked out ahead of time, so that the app need not draw each symbol
/// when it opens, and so that an icon looks the same on every version of macOS.
enum DotIcons {
    /// The icons are this many dots to a side.
    static let size = \(DotIcons.size)

    /// The brightness of each dot, row by row, for each symbol.
    static let cells: [String: [UInt8]] = packed.compactMapValues { Data(base64Encoded: $0).map { [UInt8]($0) } }

    private static let packed: [String: String] = [
\(lines.joined(separator: "\n"))
    ]
}

"""
do {
    try file.write(to: place, atomically: true, encoding: .utf8)
    print("\(lines.count) icons written to \(place.path)")
} catch {
    print("could not write \(place.path)")
    exit(1)
}
if !missing.isEmpty {
    print("no such symbol on this Mac: \(missing.joined(separator: ", "))")
    exit(1)
}
