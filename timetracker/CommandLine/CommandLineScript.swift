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
        /// JSON list of `console.log` lines.
        let logs: String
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

    /// Runs as a normal program (taking the last expression); wraps in a
    /// function only when there is a top-level `return`.
    func run(script: String) throws -> Output {
        let program = "\"use strict\"; \(script)\n"
        let wrapped = "(function () { \"use strict\"; \(script)\n})()"
        let hasReturn = isValid(program) == false && isValid(wrapped)
        let value = context.evaluateScript(hasReturn ? wrapped : program, withSourceURL: URL(string: Self.scriptName))
        try check(lineCount: script.components(separatedBy: "\n").count)
        return try finish(scriptValue: value, explicitReturn: hasReturn)
    }

    private func isValid(_ source: String) -> Bool {
        let source = JSStringCreateWithUTF8CString(source)
        defer { JSStringRelease(source) }
        return JSCheckScriptSyntax(context.jsGlobalContextRef, source, nil, 1, nil)
    }

    private func finish(result: String) throws -> Output {
        let (commit, logs) = try extractFinish()
        return Output(result: result, commit: commit, logs: logs)
    }

    private func finish(scriptValue: JSValue?, explicitReturn: Bool) throws -> Output {
        let (commit, logs) = try extractFinish()
        if !explicitReturn, !commit.isEmpty {
            return Output(result: "null", commit: commit, logs: logs)
        }
        let result = tool.invokeMethod("output", withArguments: [scriptValue as Any])
        try check()
        return Output(result: result?.toString() ?? "null", commit: commit, logs: logs)
    }

    private func extractFinish() throws -> (CommandLineCommit, String) {
        let parts = tool.invokeMethod("finish", withArguments: [])?.toArray() as? [String]
        try check()
        guard let parts, parts.count == 2 else {
            throw CommandLineError(code: .script, message: "The script broke tt.js.")
        }
        return try (CommandLineCoding.decode(CommandLineCommit.self, from: Data(parts[0].utf8)), parts[1])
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
