import Foundation

/// The app's own program doubles as a command for Terminal and scripts:
///
///   Dotbelt list                                   every tool
///   Dotbelt help compress-images                   a tool's settings
///   Dotbelt compress-images --quality=small --into ~/Desktop a.jpg b.png
///   echo '{"a":1}' | Dotbelt json-formatter --indent=4
///
/// New files go into the folder given with --into, or the folder the command is run in.
enum Command {
    /// Runs a command and ends the program, if the program was started as one. Otherwise returns, and
    /// the app opens as usual.
    static func runIfAsked() {
        let words = Array(CommandLine.arguments.dropFirst())
        guard let first = words.first else { return }
        switch first {
        case "mcp":
            Agents.serve()
        case "list":
            list()
        case "help", "--help", "-h":
            if words.count > 1, let tool = Catalog.tool(words[1]) { help(tool) } else { usage() }
        default:
            guard let tool = Catalog.tool(first) else {
                // A word shaped like a tool's name that is no tool is a slip, and is said to be one.
                // Anything else (a file, or what macOS passes when it opens an app) lets the window open.
                let shaped = first.range(of: "^[a-z][a-z0-9-]*$", options: .regularExpression) != nil
                guard shaped, !FileManager.default.fileExists(atPath: first) else { return }
                say("There is no tool called \(first). \"\(Look.name) list\" shows them all.")
                exit(2)
            }
            run(tool, Array(words.dropFirst()))
        }
        exit(0)
    }

    private static func say(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }

    private static func usage() {
        print("""
        \(Look.name): \(Catalog.all.count) tools.

          \(Look.name) list                     every tool
          \(Look.name) help <tool>              a tool's settings
          \(Look.name) mcp                      serve the tools to an AI app (Model Context Protocol)
          \(Look.name) <tool> [--setting=value] [--into <folder>] <files>
          \(Look.name) <tool> [--setting=value] <text>      (or text on standard input)
        """)
    }

    private static func list() {
        for group in ToolGroup.allCases {
            let tools = Catalog.tools(in: group).filter { !($0 is ScreenTool) }
            guard !tools.isEmpty else { continue }
            print("\n\(group.name)")
            for tool in tools {
                print("  \(tool.info.id.padding(toLength: 22, withPad: " ", startingAt: 0)) \(tool.info.summary)")
            }
        }
    }

    private static func help(_ tool: Tool) {
        print("\(tool.info.name): \(tool.info.summary)")
        let options = (tool as? FileTool)?.options ?? (tool as? TextTool)?.options ?? []
        if let tool = tool as? TextTool {
            for slot in tool.slots { print("  --\(slot.key)=<text>".padding(toLength: 30, withPad: " ", startingAt: 0) + slot.label) }
        }
        for option in options {
            var values = ""
            switch option.kind {
            case .pick(let choices): values = choices.map(\.0).joined(separator: " | ")
            case .slider(let range, _, let unit): values = "\(Int(range.lowerBound)) to \(Int(range.upperBound))\(unit.isEmpty ? "" : " " + unit)"
            case .toggle: values = "yes | no"
            case .text, .secret: values = "text"
            }
            print("  --\(option.key)=\(option.start)".padding(toLength: 30, withPad: " ", startingAt: 0) + "\(option.label): \(values)")
        }
        if tool is ScreenTool { print("  This tool is used in the app's window.") }
    }

    private static func run(_ tool: Tool, _ words: [String]) {
        var changes: [String: String] = [:]
        var rest: [String] = []
        var into: String?
        var index = 0
        while index < words.count {
            let word = words[index]
            if word == "--into", index + 1 < words.count {
                into = words[index + 1]
                index += 1
            } else if word.hasPrefix("--"), let equals = word.firstIndex(of: "=") {
                changes[String(word[word.index(word.startIndex, offsetBy: 2)..<equals])] = String(word[word.index(after: equals)...])
            } else {
                rest.append(word)
            }
            index += 1
        }

        if let tool = tool as? FileTool {
            let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            let folder = into.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, relativeTo: here).standardizedFileURL } ?? here
            let given = rest.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, relativeTo: here).standardizedFileURL }
            let inputs = tool.takesFolders ? given : FileList.gather(given, kinds: tool.accepts)
            guard inputs.count >= tool.least else {
                say(inputs.isEmpty ? "Give \(tool.info.name) some files to work on." : "\(tool.info.name) needs at least \(tool.least) files.")
                exit(2)
            }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let job = Job(inputs: inputs, settings: Settings(for: tool.options, changes), folder: folder)
            do {
                var failed = false
                for output in try tool.run(job) {
                    if output.failed {
                        failed = true
                        say("\(output.source?.lastPathComponent ?? tool.info.name): \(output.note)")
                    } else {
                        print(output.file?.path ?? output.text ?? output.note)
                    }
                }
                exit(failed ? 1 : 0)
            } catch {
                say(error.localizedDescription)
                exit(1)
            }
        } else if let tool = tool as? TextTool {
            var input: [String: String] = [:]
            for slot in tool.slots {
                if let value = changes[slot.key] { input[slot.key] = value }
            }
            // Text that was not named goes to the first box that is still empty: from the words after
            // the tool's name, or from standard input.
            if let slot = tool.slots.first(where: { input[$0.key] == nil }) {
                if !rest.isEmpty {
                    input[slot.key] = rest.joined(separator: " ")
                } else if isatty(0) == 0 {
                    input[slot.key] = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
                }
            }
            let result = tool.run(input, Settings(for: tool.options, changes))
            if result.failed {
                say(result.text)
                exit(1)
            }
            print(result.text)
        } else {
            say("\(tool.info.name) is used in the app's window.")
            exit(2)
        }
    }
}
