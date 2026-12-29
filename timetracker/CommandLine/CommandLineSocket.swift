#if targetEnvironment(macCatalyst)
import Foundation

/// A Unix socket in the App Group container. Each connection carries one
/// request, a line of JSON, and one reply, which ends with the connection. The
/// end of the line ends the request: closing the sending side before the app
/// has accepted the connection can go unnoticed there.
nonisolated enum CommandLineSocket {
    struct Failure: Error {
        let call: String
        let code = errno
    }

    /// JSON has no bare line break inside.
    static let endOfRequest = UInt8(ascii: "\n")

    static var path: String? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: "group.me.mezorewww.timetracker")?
            // A test host must not answer for the installed app.
            .appending(path: AppRuntimeEnvironment.isTestHost ? "cli-test.sock" : "cli.sock")
            .path(percentEncoded: false)
    }

    static func open() throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw Failure(call: "socket") }
        disableSignal(on: descriptor)
        return descriptor
    }

    /// Writing to a peer that went away fails instead of ending the process.
    static func disableSignal(on descriptor: Int32) {
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    static func withAddress<Result>(
        of path: String,
        _ body: (UnsafePointer<sockaddr>, socklen_t) -> Result
    ) throws -> Result {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            errno = ENAMETOOLONG
            throw Failure(call: "address")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes.map(UInt8.init(bitPattern:))) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    /// Reads up to `end`, or without one until the other side closes. Nil when
    /// it closed before `end`: a request cut short must not run.
    static func readData(from descriptor: Int32, upTo end: UInt8? = nil) throws -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count == 0 { return end == nil ? data : nil }
            if count > 0 {
                if let end, let index = buffer[..<count].firstIndex(of: end) { return data + buffer[..<index] }
                data.append(contentsOf: buffer[..<count])
            } else if errno != EINTR {
                throw Failure(call: "read")
            }
        }
    }

    static func write(_ data: Data, to descriptor: Int32) throws {
        try data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = Darwin.write(descriptor, bytes.baseAddress! + sent, bytes.count - sent)
                if count > 0 {
                    sent += count
                } else if errno != EINTR {
                    throw Failure(call: "write")
                }
            }
        }
    }

    /// Sends one request to the app. Nil when no app is listening.
    static func send(_ request: Data) throws -> Data? {
        guard let path else { return nil }
        let descriptor = try open()
        defer { close(descriptor) }
        guard try withAddress(of: path, { connect(descriptor, $0, $1) }) == 0 else {
            if errno == ENOENT || errno == ECONNREFUSED { return nil }
            throw Failure(call: "connect")
        }
        try write(request + [endOfRequest], to: descriptor)
        // An app from before the line break, still open after an update, waits for this.
        shutdown(descriptor, SHUT_WR)
        return try readData(from: descriptor)
    }
}

/// Answers command line requests while the app runs.
final nonisolated class CommandLineListener {
    private let source: DispatchSourceRead
    private let path: String

    init(handler: @escaping @Sendable (Data) async -> Data) throws {
        guard let path = CommandLineSocket.path else {
            errno = ENOENT
            throw CommandLineSocket.Failure(call: "container")
        }
        let descriptor = try CommandLineSocket.open()
        // Left behind by an app that was killed.
        unlink(path)
        guard try CommandLineSocket.withAddress(of: path, { bind(descriptor, $0, $1) }) == 0,
              listen(descriptor, 8) == 0
        else {
            let failure = CommandLineSocket.Failure(call: "bind")
            close(descriptor)
            throw failure
        }
        self.path = path
        // Someone waits for the answer, also while the app is in the background.
        let queue = DispatchQueue(label: "\(AppIdentity.bundleIdentifier).cli", qos: .userInitiated, attributes: .concurrent)
        source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler {
            let connection = accept(descriptor, nil, nil)
            guard connection >= 0 else { return }
            CommandLineSocket.disableSignal(on: connection)
            queue.async {
                guard let request = try? CommandLineSocket.readData(from: connection, upTo: CommandLineSocket.endOfRequest) else {
                    close(connection)
                    return
                }
                Task(priority: .userInitiated) {
                    let reply = await handler(request)
                    try? CommandLineSocket.write(reply, to: connection)
                    close(connection)
                }
            }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
    }

    func stop() {
        unlink(path)
        source.cancel()
    }
}
#endif
