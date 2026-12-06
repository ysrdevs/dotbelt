import Foundation

/// The tools that have a screen of their own instead of the usual one.
enum ScreensShelf {
    static let tools: [Tool] = [
        ScreenTool(info: ToolInfo(
            id: "color-picker", name: "Colour Picker", summary: "Pick any colour on screen and copy it as code.",
            group: .images, symbol: "eyedropper", words: ["color", "hex", "rgb", "hsl", "eyedropper", "sample"]
        )),
        ScreenTool(info: ToolInfo(id: "redact-image", name: "Redact Image", summary: "Hide parts of a picture for good.", group: .images, symbol: "square.dashed.inset.filled", words: ["censor", "blur", "pixelate", "black out", "hide", "privacy", "screenshot", "text", "faces", "sensitive", "cover"])),
        ScreenTool(info: ToolInfo(
            id: "organise-pages", name: "Organise Pages", summary: "Move, turn and take out the pages of a PDF.",
            group: .pdf, symbol: "square.grid.3x3.fill", words: ["reorder", "rearrange", "delete", "remove", "organize", "sort", "pages"]
        )),
        ScreenTool(info: ToolInfo(
            id: "sign-pdf", name: "Sign PDF", summary: "Put your signature on a PDF: drawn, typed or from a photo.",
            group: .pdf, symbol: "pencil.line", words: ["signature", "sign", "autograph", "contract", "form", "initials"]
        )),
        ScreenTool(info: ToolInfo(id: "web-page-to-pdf", name: "Web Page to PDF", summary: "Save a web page as a PDF with real pages.", group: .pdf, symbol: "safari", words: ["website", "site", "url", "link", "address", "html", "browser", "article", "print", "internet"])),
        ScreenTool(info: ToolInfo(
            id: "qr-code", name: "QR Code", summary: "Make a QR code, or read one from a picture.",
            group: .files, symbol: "qrcode", words: ["barcode", "scan", "wifi", "link"]
        )),
        ScreenTool(info: ToolInfo(
            id: "batch-rename", name: "Batch Rename", summary: "Rename many files at once, and undo it.",
            group: .files, symbol: "character.cursor.ibeam", words: ["rename", "number", "replace", "prefix", "suffix"]
        )),
        ScreenTool(info: ToolInfo(
            id: "find-duplicates", name: "Find Duplicates", summary: "Find files that are the same and bin the extras.",
            group: .files, symbol: "square.on.square", words: ["duplicate", "copies", "identical", "space", "clean"]
        )),
        ScreenTool(info: ToolInfo(
            id: "record-screen", name: "Record Screen", summary: "Record a screen, a window or an app as a video.",
            group: .media, symbol: "record.circle", words: ["capture", "screencast", "video", "recording", "demo"]
        )),
        ScreenTool(info: Recorder.info),
        ScreenTool(info: ToolInfo(
            id: "keep-awake", name: "Keep Awake", summary: "Keep this Mac awake for a while, or while an app runs.",
            group: .mac, symbol: "cup.and.saucer.fill", words: ["caffeine", "caffeinate", "sleep", "screen", "insomnia", "amphetamine", "render", "export", "download", "until"]
        )),
        ScreenTool(info: Countdown.info),
        ScreenTool(info: ToolInfo(
            id: "speed-test", name: "Speed Test", summary: "Measure download, upload and delay with Apple's test.",
            group: .mac, symbol: "speedometer", words: ["internet", "network", "wifi", "bandwidth", "mbps", "ping"]
        )),
        ScreenTool(info: Disks.info),
        ScreenTool(info: DiskSpeed.info),
        ScreenTool(info: Keys.info),
        ScreenTool(info: Patterns.info),
        ScreenTool(info: Levels.info),
        ScreenTool(info: ToolInfo(
            id: "uninstall-apps", name: "Uninstall Apps", summary: "Remove an app and everything it left behind.",
            group: .mac, symbol: "xmark.app", words: ["remove", "delete", "leftovers", "clean", "appcleaner", "trash", "caches", "preferences"]
        )),
        ScreenTool(info: ToolInfo(
            id: "login-items", name: "Login Items", summary: "See everything that starts by itself on this Mac.",
            group: .mac, symbol: "power", words: ["startup", "launch", "agents", "daemons", "background", "boot", "autostart"]
        )),
        ScreenTool(info: ToolInfo(
            id: "large-files", name: "Large Files", summary: "See what takes up the most room in a folder.",
            group: .files, symbol: "align.horizontal.left.fill", words: ["space", "storage", "disk", "size", "biggest", "full", "clean", "usage"]
        )),
        ScreenTool(info: ToolInfo(
            id: "text-to-speech", name: "Text to Speech", summary: "Hear text read aloud, or save it as a sound file.",
            group: .text, symbol: "person.wave.2.fill", words: ["speak", "say", "voice", "read aloud", "narrate", "audio", "tts", "m4a", "aiff"]
        )),
        ScreenTool(info: Asking.info),
    ]
}
