import Foundation
import JavaScriptCore

/// One run of a script or command on one state. JavaScriptCore gives a script
/// the language and nothing else: no files, no network, no timers.
@MainActor
struct CommandLineScript {
    struct Output {
        /// JSON for a script, text for a command.
        let result: String
        let commit: CommandLineCommit
        /// JSON lists.
        let changes: String
        let logs: String
        /// The changes for people, one per line.
        let changeLines: String
    }

    private static let scriptName = "script.js"

    private let context: JSContext
    private let tool: JSValue

    /// Without a state only the help is available.
    init(state: Data?) throws {
        guard let context = JSContext(),
              let url = Bundle.main.url(forResource: "tt", withExtension: "js")
        else { throw CommandLineError(code: .unavailable, message: "The app is damaged: tt.js is missing.") }
        self.context = context
        let makeTool = try context.evaluateScript(String(contentsOf: url, encoding: .utf8), withSourceURL: url)
        let uuid: @convention(block) () -> String = { UUID().uuidString }
        let deterministicID: @convention(block) (String, String, String) -> String = { table, first, second in
            switch table {
            case "taskQuantityGoals":
                if let taskID = UUID(uuidString: first) {
                    return TaskProgressIdentity.quantityGoalID(taskID: taskID).uuidString
                }
            case "taskRecurrenceRules":
                if let taskID = UUID(uuidString: first) {
                    return TaskProgressIdentity.recurrenceRuleID(templateTaskID: taskID).uuidString
                }
            case "taskRecurrenceOccurrences":
                if let ruleID = UUID(uuidString: first), second.isEmpty == false {
                    return TaskProgressIdentity.recurrenceOccurrenceID(ruleID: ruleID, dayKey: second).uuidString
                }
            default:
                break
            }
            return UUID().uuidString
        }
        let json = state.map { String(decoding: $0, as: UTF8.self) } ?? "null"
        guard let tool = makeTool?.call(withArguments: [
            json,
            JSValue(object: uuid, in: context) as Any,
            JSValue(object: deterministicID, in: context) as Any,
        ])
        else { throw CommandLineError(code: .script, message: "tt.js did not run.") }
        self.tool = tool
        try check()
    }

    var usage: String {
        tool.objectForKeyedSubscript("usage").toString()
    }

    func hasCommand(_ name: String) -> Bool {
        tool.invokeMethod("hasCommand", withArguments: [name]).toBool()
    }

    func run(command: String, arguments: [String]) throws -> Output {
        let text = tool.invokeMethod("command", withArguments: [command, arguments])
        try check()
        return try finish(result: text?.toString() ?? "")
    }

    /// Runs an expression, or the body of a function.
    func run(script: String) throws -> Output {
        // On the first line, so the lines in errors are those of the script.
        let start = "(function () { \"use strict\"; "
        let expression = script.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ";")))
        var source = "\(start)return (\(expression)\n) })()"
        if isValid(source) == false {
            source = "\(start)\(script)\n})()"
        }
        let value = context.evaluateScript(source, withSourceURL: URL(string: Self.scriptName))
        try check(lineCount: script.components(separatedBy: "\n").count)
        let result = tool.invokeMethod("output", withArguments: [value as Any])
        try check()
        return try finish(result: result?.toString() ?? "null")
    }

    private func isValid(_ source: String) -> Bool {
        let source = JSStringCreateWithUTF8CString(source)
        defer { JSStringRelease(source) }
        return JSCheckScriptSyntax(context.jsGlobalContextRef, source, nil, 1, nil)
    }

    private func finish(result: String) throws -> Output {
        let parts = tool.invokeMethod("finish", withArguments: [])?.toArray() as? [String]
        try check()
        guard let parts, parts.count == 4 else {
            throw CommandLineError(code: .script, message: "The script broke tt.js.")
        }
        return try Output(
            result: result,
            commit: CommandLineCoding.decode(CommandLineCommit.self, from: Data(parts[0].utf8)),
            changes: parts[1],
            logs: parts[2],
            changeLines: parts[3]
        )
    }

    /// JavaScriptCore blames a call at the end of an expression on the line after.
    private func check(lineCount: Int = .max) throws {
        guard let exception = context.exception else { return }
        context.exception = nil
        // An error thrown in tt.js belongs to the line that called it.
        let stack = exception.isObject ? exception.objectForKeyedSubscript("stack")?.toString() ?? "" : ""
        let line = stack.firstMatch(of: /script\.js:(\d+)/).flatMap { Int($0.1) }
            ?? (exception.isObject && exception.objectForKeyedSubscript("sourceURL")?.toString() == Self.scriptName
                ? exception.objectForKeyedSubscript("line").map { Int($0.toInt32()) } : nil)
        var message = exception.toString() ?? "Unknown error"
        if message.hasPrefix("Error: ") { message.removeFirst("Error: ".count) }
        if message.contains("not extensible") || message.contains("readonly property") {
            message += " The field does not exist or is read-only, or the list is: see tt skill"
        }
        throw CommandLineError(code: .script, message: message, line: line.map { min($0, lineCount) })
    }
}
