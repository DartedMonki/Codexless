import Foundation

struct CodexlessServices {
    private static let http = "local.codexless.http"
    private static let browser = "local.codexless.browser"
    private static var domain: String { "gui/\(getuid())" }

    private struct LaunchError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func start() throws {
        let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
        try startAgent(http, in: directory)
        try startAgent(browser, in: directory, optional: true)
    }

    static func stop() throws {
        try stopAgent(http)
        try stopAgent(browser)
    }

    static func isHTTPRunning() throws -> Bool {
        try agentPID(http) != nil
    }

    static func startAgent(_ label: String, in directory: URL, optional: Bool = false) throws {
        let target = "\(domain)/\(label)"
        if try !isLoaded(target) {
            let file = directory.appendingPathComponent("\(label).plist")
            if !FileManager.default.fileExists(atPath: file.path) {
                if optional { return }
                throw LaunchError(message: "The Codexless HTTP LaunchAgent is missing.")
            }
            let result = try launchctl(["bootstrap", domain, file.path])
            if result.status != 0, try !isLoaded(target) {
                throw LaunchError(message: "\(label)\n\(result.message)")
            }
        }
        let result = try launchctl(["kickstart", target])
        if result.status != 0 { throw LaunchError(message: "\(label)\n\(result.message)") }
    }

    static func stopAgent(_ label: String) throws {
        let target = "\(domain)/\(label)"
        guard try isLoaded(target) else { return }
        let pid = try agentPID(label)
        let result = try launchctl(["bootout", target])
        if result.status != 0, try isLoaded(target) {
            throw LaunchError(message: "\(label)\n\(result.message)")
        }
        if let pid { try waitForExit(pid, label: label) }
    }

    private static func agentPID(_ label: String) throws -> pid_t? {
        let result = try launchctl(["list"], includeOutput: true)
        guard result.status == 0 else { throw LaunchError(message: result.message) }
        for line in result.message.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            if fields.count == 3, fields[2] == label { return pid_t(fields[0]) }
        }
        return nil
    }

    private static func waitForExit(_ pid: pid_t, label: String) throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while kill(pid, 0) == 0 || errno == EPERM {
            guard ContinuousClock.now < deadline else {
                throw LaunchError(message: "\(label) is still shutting down.")
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    private static func isLoaded(_ target: String) throws -> Bool {
        let result = try launchctl(["print", target])
        if result.status == 113 { return false }
        if result.status != 0 { throw LaunchError(message: result.message) }
        return true
    }

    private static func launchctl(_ arguments: [String], includeOutput: Bool = false) throws -> (status: Int32, message: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let output = Pipe()
        if includeOutput {
            process.standardOutput = output
        } else {
            process.standardOutput = FileHandle.nullDevice
        }
        process.standardError = output
        try process.run()
        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30, execute: timeout)
        defer { timeout.cancel() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let detail = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus, detail.isEmpty ? "launchd exited with code \(process.terminationStatus)." : detail)
    }
}
