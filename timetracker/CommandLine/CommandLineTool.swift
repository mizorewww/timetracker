#if targetEnvironment(macCatalyst)
import Foundation

/// The process behind `tt`. A script runs here, not in the app, so one that
/// never ends takes nothing with it.
enum CommandLineTool {
    private static let scriptSeconds = 10.0
    private static let launchSeconds = 20.0

    static func run(_ arguments: [String]) -> Never {
        let cleaned = arguments.filter { $0 != AppRuntimeEnvironment.uiTestingArgument }
        let commandName = cleaned.first { $0 != "--dry-run" && $0 != "--read-only" }
        let isScript = commandName == "js"
        do {
            try perform(cleaned)
            exit(EXIT_SUCCESS)
        } catch {
            fail(error as? CommandLineError ?? CommandLineError(code: .unavailable, message: "\(error)"), asJSON: isScript)
        }
    }

    private static func perform(_ arguments: [String]) throws {
        let isDryRun = arguments.contains("--dry-run")
        let isReadOnly = arguments.contains("--read-only")
        var arguments = arguments.filter { $0 != "--dry-run" && $0 != "--read-only" }
        let help = try CommandLineScript(state: nil)
        let name = arguments.isEmpty ? "help" : arguments.removeFirst()
        let wantsHelp = arguments.contains("--help") || arguments.contains("-h")
        if ["help", "--help", "-h"].contains(name) || (wantsHelp && name != "js") {
            return print(help.usage)
        }
        if name == "skill" || (name == "js" && (wantsHelp || (arguments.isEmpty && isatty(STDIN_FILENO) == 1))) {
            return try print(skill())
        }
        if name == "undo" {
            if let opt = arguments.first(where: { $0.hasPrefix("-") }) {
                throw CommandLineError(code: .usage, message: "undo: unknown option \(opt). Options: --dry-run")
            }
            guard arguments.isEmpty else {
                throw CommandLineError(code: .usage, message: "undo takes no arguments.")
            }
            if isReadOnly {
                throw CommandLineError(code: .refused, message: "Read-only mode refuses changes.")
            }
            let lines = try send(CommandLineRequest(undo: true, isDryRun: isDryRun)).changes ?? []
            return print(lines.isEmpty ? "Nothing to undo" : lines.joined(separator: "\n"))
        }
        guard name == "js" else {
            if name.hasPrefix("-") {
                throw CommandLineError(code: .usage, message: "Unknown option \(name). Options: --dry-run, --read-only, --help")
            }
            guard help.hasCommand(name) else {
                throw CommandLineError(code: .usage, message: "Unknown command \"\(name)\". See tt help")
            }
            let read = try help.reads(name, arguments: arguments).read
            let (output, changes) = try save(reading: read, isDryRun: isDryRun, isReadOnly: isReadOnly, isScript: false) {
                try $0.run(command: name, arguments: arguments)
            }
            return print(isDryRun ? (changes.isEmpty ? "Nothing would change" : changes.joined(separator: "\n")) : output.result)
        }

        let read: CommandLineRead?
        do { (read, arguments) = try help.reads(name, arguments: arguments) }
        catch let error as CommandLineError { throw CommandLineError(code: .usage, message: error.message) }
        guard arguments.count <= 1 else {
            throw CommandLineError(code: .usage, message: "Quote the script, or pass it on standard input.")
        }
        let script = arguments.first ?? String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        let (output, changes) = try save(reading: read, isDryRun: isDryRun, isReadOnly: isReadOnly, isScript: true) {
            try $0.run(script: script)
        }
        let changesJSON = try String(decoding: CommandLineCoding.encode(changes), as: UTF8.self)
        print("{\"result\":\(output.result),\"changes\":\(changesJSON),\"logs\":\(output.logs)}")
    }

    /// What an agent needs to know, ready to save as a SKILL.md.
    private static func skill() throws -> String {
        guard let url = Bundle.main.url(forResource: "tt-skill", withExtension: "md") else {
            throw CommandLineError(code: .unavailable, message: "The app is damaged: tt-skill.md is missing.")
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Runs on the current state and saves the outcome. When any row changed
    /// in between, it runs again on the new state: it has done nothing yet.
    private static func save(
        reading read: CommandLineRead?,
        isDryRun: Bool,
        isReadOnly: Bool,
        isScript: Bool,
        _ run: (CommandLineScript) throws -> CommandLineScript.Output
    ) throws -> (CommandLineScript.Output, [String]) {
        for attempt in 1 ... 3 {
            let raw = try sendRaw(CommandLineRequest(read: read))
            if raw.starts(with: Data("{\"error\":".utf8)), let error = try CommandLineCoding.decode(CommandLineReply.self, from: raw).error { throw error }
            guard raw.starts(with: Data("{\"state\":".utf8)) else { break }
            let limit = DispatchWorkItem {
                fail(CommandLineError(code: .script, message: "The script did not end within 10 seconds."), asJSON: isScript)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + scriptSeconds, execute: limit)
            let output = try run(CommandLineScript(state: raw))
            limit.cancel()
            guard output.commit.isEmpty == false else { return (output, []) }
            if isReadOnly {
                throw CommandLineError(code: .refused, message: "Read-only mode refuses changes.")
            }
            var commit = output.commit
            commit.isDryRun = isDryRun
            do {
                let changes = try send(CommandLineRequest(commit: commit)).changes ?? []
                return (output, changes)
            } catch let error as CommandLineError where error.code == .conflict && attempt < 3 {}
        }
        throw CommandLineError(code: .unavailable, message: "The app sent no data.")
    }

    private static func sendRaw(_ request: CommandLineRequest) throws -> Data {
        let data = try CommandLineCoding.encode(request)
        guard let answer = try CommandLineSocket.send(data) ?? launchingApp({ try CommandLineSocket.send(data) }) else {
            throw CommandLineError(code: .unavailable, message: "Time Tracker did not answer. Open it and try again.")
        }
        return answer
    }

    private static func send(_ request: CommandLineRequest) throws -> CommandLineReply {
        let reply = try CommandLineCoding.decode(CommandLineReply.self, from: sendRaw(request))
        if let error = reply.error { throw error }
        return reply
    }

    /// Opens the app in the background and waits until it listens.
    private static func launchingApp(_ send: () throws -> Data?) throws -> Data? {
        // `open` drops the arguments of a sandboxed caller, so a test would
        // open the app on the user's own data.
        guard AppRuntimeEnvironment.isTestHost == false else { return nil }
        guard CommandLineAccess.isEnabled else {
            throw CommandLineError(
                code: .unavailable,
                message: "Command line access is off. Turn it on in Time Tracker: Settings > Advanced."
            )
        }
        var pid: pid_t = 0
        var words = ["open", "-g", "-j", Bundle.main.bundlePath].map { strdup($0) } + [nil]
        guard posix_spawn(&pid, "/usr/bin/open", nil, nil, &words, environ) == 0 else { return nil }
        waitpid(pid, nil, 0)
        let deadline = Date(timeIntervalSinceNow: launchSeconds)
        while Date() < deadline {
            usleep(200_000)
            if let answer = try send() { return answer }
        }
        return nil
    }

    private nonisolated static func fail(_ error: CommandLineError, asJSON: Bool) -> Never {
        let json = asJSON ? try? CommandLineCoding.encode(["error": error]) : nil
        let text = json.map { String(decoding: $0, as: UTF8.self) } ?? "tt: \(error.message)"
        FileHandle.standardError.write(Data("\(text)\n".utf8))
        let status: Int32 = switch error.code {
        case .script, .refused: 1
        case .usage: 2
        case .unavailable: 3
        case .conflict: 4
        }
        _exit(status)
    }
}
#endif
