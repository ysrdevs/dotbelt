// Runs every tool with no app, on made-up files, and checks what comes out.
//
// All of it:
//   swiftc -O -j16 $(find Dotbelt/Core -name '*.swift') Tools/check/*.swift -o /tmp/dotbelt-check && /tmp/dotbelt-check /tmp/dotbelt-check-files
//
// One shelf (here Images), which only needs that shelf's folder to compile:
//   swiftc -O -D ONLY_IMAGES Dotbelt/Core/Kit/*.swift Dotbelt/Core/Images/*.swift \
//     Tools/check/Support.swift Tools/check/ImagesChecks.swift Tools/check/main.swift -o /tmp/dotbelt-check-images
//
// The checks of updates alone (Tools/check/UpdateChecks.swift) need Kit and Update:
//   swiftc -O -D ONLY_UPDATE Dotbelt/Core/Kit/*.swift Dotbelt/Core/Update/*.swift \
//     Tools/check/Support.swift Tools/check/UpdateChecks.swift Tools/check/main.swift -o /tmp/dotbelt-check-update
//
// The folder given is emptied first. Nothing outside it is written, and nothing goes to the Trash.

import Foundation

// A second copy started by the Keep Awake checks does only that, before any folder is touched.
#if ONLY_KIT || ONLY_IMAGES || ONLY_PDF || ONLY_MEDIA || ONLY_TEXT || ONLY_FILES || ONLY_DEVELOPER || ONLY_MAC || ONLY_GIF || ONLY_LOCK || ONLY_APPS || ONLY_CODECS || ONLY_UPDATE
#else
holdAwakeIfAsked()
#endif

scratch = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/dotbelt-check-files").absoluteURL
try? FileManager.default.removeItem(at: scratch)
try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
// The libraries that write MP3 and WebP are looked for in the folder given second, or in build/codecs
// where this was started from. Without them those two kinds are not checked, and that is said.
Codecs.folders = [URL(fileURLWithPath: CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "build/codecs").absoluteURL]
// Anything a tool moves to the Trash goes to a folder in here instead. The real Trash is never touched.
Bin.standIn = scratch.appendingPathComponent("trash", isDirectory: true)

#if ONLY_KIT
checkKit()
#elseif ONLY_IMAGES
checkImages()
#elseif ONLY_PDF
checkPDF()
#elseif ONLY_MEDIA
checkMedia()
#elseif ONLY_TEXT
checkText()
#elseif ONLY_FILES
checkFiles()
#elseif ONLY_DEVELOPER
checkDeveloper()
#elseif ONLY_SCREENS
checkScreens()
#elseif ONLY_MAC
checkMac()
#elseif ONLY_GIF
checkGIF()
#elseif ONLY_LOCK
checkLock()
#elseif ONLY_APPS
checkApps()
#elseif ONLY_CODECS
checkCodecs()
#elseif ONLY_UPDATE
checkUpdate()
#else
checkKit()
checkImages()
checkPDF()
checkMedia()
checkText()
checkFiles()
checkDeveloper()
checkScreens()
checkMac()
checkGIF()
checkLock()
checkApps()
checkCodecs()
checkUpdate()
section("Catalog")
check(Set(Catalog.all.map(\.info.id)).count == Catalog.all.count, "no two tools share an id")
check(Catalog.search("pdf merge").first?.info.id == "merge-pdf", "searching \"pdf merge\" finds Merge PDFs first")
check(Catalog.search("zzzz").isEmpty, "searching nonsense finds nothing")
check(Catalog.search("pomodoro").first?.info.id == "focus-timer" && Catalog.search("timer").first?.info.id == "focus-timer" && Catalog.search("countdown").first?.info.id == "focus-timer", "searching timer, countdown or pomodoro finds Focus Timer first")
check(Catalog.search("caffeine").first?.info.id == "keep-awake" && Catalog.search("awake").first?.info.id == "keep-awake" && Catalog.search("webcam").first?.info.id == "camera-mic-check" && Catalog.search("in use").contains { $0.info.id == "camera-mic-check" }, "Keep Awake and Camera & Mic are found by what they are for")
check(Catalog.all.count == 100 && Catalog.tools(in: .mac).count == 11, "there are 100 tools, 11 of them on the Mac shelf")
let unbaked = Catalog.all.map(\.info.symbol).filter { DotIcons.cells[$0]?.count != DotIcons.size * DotIcons.size }
if !unbaked.isEmpty { print("     not worked out: \(Set(unbaked).sorted().joined(separator: ", ")). Run Tools/bake.") }
check(unbaked.isEmpty, "every tool's icon has been worked out ahead of time (Tools/bake)")
print("\n\(Catalog.all.count) tools")
#endif

print(failures == 0 ? "\nall \(passes) checks passed" : "\n\(failures) of \(passes + failures) checks FAILED")
exit(failures == 0 ? 0 : 1)
