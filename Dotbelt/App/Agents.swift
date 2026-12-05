import Foundation

/// Lets AI apps use the tools. Started as `Dotbelt mcp`, the program speaks the Model Context Protocol on
/// its standard input and output: one JSON message to a line. An AI app that is told about it can then
/// compress, convert, merge and so on when asked to, on this Mac. Nothing is sent anywhere.
///
/// Only tools that make new files or work on text are offered. The ones that change or remove files
/// (renaming, finding duplicates) stay in the window.
enum Agents {
    private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    static func serve() -> Never {
        while let line = readLine(strippingNewline: true) {
            guard let data = line.data(using: .utf8),
                  let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let method = message["method"] as? String
            else { continue }
            let id = message["id"]
            let params = message["params"] as? [String: Any] ?? [:]
            switch method {
            case "initialize":
                reply(id, [
                    "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                    "capabilities": ["tools": [String: Any]()],
                    "serverInfo": ["name": Look.name.lowercased(), "version": version],
                    "instructions": "Tools that work on files on this Mac. Give full paths. New files are made; originals are never changed.",
                ])
            case "ping":
                reply(id, [String: Any]())
            case "tools/list":
                reply(id, ["tools": offered.map(describe)])
            case "tools/call":
                reply(id, call(params))
            default:
                // Notices need no answer. Anything else asked for is not something this server does.
                if id != nil { send(["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": -32601, "message": "Method not found"]]) }
            }
        }
        exit(0)
    }

    private static var offered: [Tool] {
        Catalog.all.filter { $0 is FileTool || $0 is TextTool }
    }

    private static func name(_ tool: Tool) -> String {
        tool.info.id.replacingOccurrences(of: "-", with: "_")
    }

    private static func send(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]) else { return }
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }

    private static func reply(_ id: Any?, _ result: [String: Any]) {
        guard let id else { return }
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }

    /// A tool as the protocol wants it: a name, what it does, and what it takes.
    private static func describe(_ tool: Tool) -> [String: Any] {
        var properties: [String: Any] = [:]
        var required: [String] = []
        var summary = tool.info.summary
        var options: [Option] = []
        if let tool = tool as? FileTool {
            options = tool.options
            properties["files"] = [
                "type": "array", "items": ["type": "string"],
                "description": "Full paths of the files to work on" + (tool.together ? ", in order." : "."),
            ]
            properties["into"] = ["type": "string", "description": "The folder for the new files. Left out, they go to \(Destination.folder.path)."]
            required = ["files"]
            summary += " Makes new files and returns their paths. The originals are not changed."
        } else if let tool = tool as? TextTool {
            options = tool.options
            for slot in tool.slots { properties[slot.key] = ["type": "string", "description": slot.label] }
            if let first = tool.slots.first { required = [first.key] }
        }
        for option in options {
            switch option.kind {
            case .pick(let choices):
                properties[option.key] = [
                    "type": "string", "enum": choices.map(\.0),
                    "description": "\(option.label): " + choices.map { "\($0.0) (\($0.1))" }.joined(separator: ", ") + ". Usually \(option.start).",
                ]
            case .slider(let range, _, let unit):
                properties[option.key] = [
                    "type": "number", "minimum": range.lowerBound, "maximum": range.upperBound,
                    "description": "\(option.label)\(unit.isEmpty ? "" : " in \(unit)"). Usually \(option.start).",
                ]
            case .toggle:
                properties[option.key] = ["type": "boolean", "description": "\(option.label). Usually \(option.start)."]
            case .text, .secret:
                properties[option.key] = ["type": "string", "description": option.label]
            }
        }
        return [
            "name": name(tool), "title": tool.info.name, "description": summary,
            "inputSchema": ["type": "object", "properties": properties, "required": required],
        ]
    }

    private static func answer(_ text: String, failed: Bool = false) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": failed]
    }

    private static func call(_ params: [String: Any]) -> [String: Any] {
        guard let wanted = params["name"] as? String, let tool = offered.first(where: { name($0) == wanted }) else {
            return answer("There is no tool with that name.", failed: true)
        }
        let given = params["arguments"] as? [String: Any] ?? [:]
        /// Whatever was given for a setting, as the text the tools expect.
        func text(_ value: Any) -> String {
            if let value = value as? Bool { return value ? "yes" : "no" }
            if let value = value as? NSNumber {
                return value.doubleValue == value.doubleValue.rounded() ? String(value.intValue) : String(value.doubleValue)
            }
            return value as? String ?? ""
        }

        if let tool = tool as? FileTool {
            let paths = given["files"] as? [String] ?? []
            let urls = paths.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            if let missing = urls.first(where: { !FileManager.default.fileExists(atPath: $0.path) }) {
                return answer("There is no file at \(missing.path).", failed: true)
            }
            let inputs = tool.takesFolders ? urls : FileList.gather(urls, kinds: tool.accepts)
            guard inputs.count >= tool.least else {
                return answer(inputs.isEmpty ? "None of those are files \(tool.info.name) takes." : "\(tool.info.name) needs at least \(tool.least) files.", failed: true)
            }
            var changes: [String: String] = [:]
            for option in tool.options { if let value = given[option.key] { changes[option.key] = text(value) } }
            let folder = (given["into"] as? String).map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? Destination.folder
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let outputs = try tool.run(Job(inputs: inputs, settings: Settings(for: tool.options, changes), folder: folder))
                let lines = outputs.map { output -> String in
                    let from = output.source.map { "\($0.lastPathComponent): " } ?? ""
                    if output.failed { return "\(from)failed. \(output.note)" }
                    var line = from + (output.file?.path ?? output.text ?? "")
                    if let file = output.file, !file.isFolder, let source = output.source {
                        line += " (\(Bytes.text(source.bytes)) → \(Bytes.text(file.bytes)))"
                    }
                    if !output.note.isEmpty { line += " · \(output.note)" }
                    if output.file != nil, let text = output.text, text.count < 4000 { line += "\n\(text)" }
                    return line
                }
                return answer(lines.joined(separator: "\n"), failed: !outputs.isEmpty && outputs.allSatisfy { $0.failed })
            } catch {
                return answer(error.localizedDescription, failed: true)
            }
        }
        if let tool = tool as? TextTool {
            var input: [String: String] = [:]
            for slot in tool.slots { if let value = given[slot.key] { input[slot.key] = text(value) } }
            var changes: [String: String] = [:]
            for option in tool.options { if let value = given[option.key] { changes[option.key] = text(value) } }
            let result = tool.run(input, Settings(for: tool.options, changes))
            return answer(result.text, failed: result.failed)
        }
        return answer("That tool is used in the app's window.", failed: true)
    }
}
