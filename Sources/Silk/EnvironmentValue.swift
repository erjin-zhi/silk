import Darwin
import Foundation
import Synchronization

protocol EnvironmentShell: Sendable { func run(executable: URL, arguments: [String], timeout: Duration) async throws -> String }

struct LoginShell: EnvironmentShell {
    enum Failure: Error, Equatable { case timedOut, unsuccessful }
    func run(executable: URL, arguments: [String], timeout: Duration) async throws -> String {
        let p = Process(), out = Pipe(); p.executableURL = executable; p.arguments = arguments
        p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = FileHandle.nullDevice
        let reader = out.fileHandleForReading, fd = reader.fileDescriptor; guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw Failure.unsuccessful }
        let deadline = ContinuousClock.now.advanced(by: timeout); try p.run()
        defer { if p.isRunning { kill(p.processIdentifier, SIGKILL) }; try? reader.close() }
        var bytes = Data(), buf = [UInt8](repeating: 0, count: 4096)
        while true {
            try Task.checkCancellation(); guard ContinuousClock.now < deadline else { throw Failure.timedOut }
            let running = p.isRunning, n = buf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n > 0 { bytes.append(contentsOf: buf.prefix(n)); continue }
            if n < 0, errno == EINTR { continue }; if n < 0, errno != EAGAIN { throw Failure.unsuccessful }
            if !running { break }; try await Task.sleep(for: .milliseconds(10))
        }
        guard p.terminationStatus == 0, let text = String(data: bytes, encoding: .utf8) else { throw Failure.unsuccessful }; return text
    }
}

final class EnvironmentValue: Sendable {
    static let shared = EnvironmentValue()
    enum Failure: LocalizedError, Equatable {
        case invalidName, missing(String)
        var errorDescription: String? {
            switch self { case .invalidName: "环境变量名不合法"; case .missing(let n): "没有找到环境变量 \(n)。请确认它已在 shell 配置里 export，或者直接把 Key 写进配置文件" }
        }
    }
    private let environment: [String: String]?, shell: any EnvironmentShell, cache = Mutex<[String: Task<String, any Error>]>([:])
    init(environment: [String: String]? = nil, shell: any EnvironmentShell = LoginShell()) { self.environment = environment; self.shell = shell }

    static func isValidName(_ name: String) -> Bool {
        guard let f = name.unicodeScalars.first?.value, (f >= 65 && f <= 90) || (f >= 97 && f <= 122) || f == 95 else { return false }
        return name.unicodeScalars.allSatisfy { let v = $0.value; return (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || (v >= 48 && v <= 57) || v == 95 }
    }
    func clearCache() { cache.withLock { $0.removeAll() } }

    func value(_ name: String) async throws -> String {
        guard Self.isValidName(name) else { throw Failure.invalidName }; try Task.checkCancellation()
        let task = cache.withLock { entries -> Task<String, any Error> in
            if let hit = entries[name] { return hit }
            let lookup = Task.detached(priority: .userInitiated) { [environment, shell] in
                let env = environment ?? ProcessInfo.processInfo.environment
                if let val = env[name], !val.isEmpty { return val }
                let path = env["SHELL"] ?? ""
                var text = try await shell.run(executable: URL(filePath: path.isEmpty ? "/bin/zsh" : path), arguments: ["-l", "-i", "-c", #"printenv "$1""#, "silk", name], timeout: .seconds(5))
                while text.last?.isNewline == true { text.removeLast() }
                guard !text.isEmpty else { throw Failure.missing(name) }; return text
            }
            entries[name] = lookup; return lookup
        }
        switch await task.result {
        case .success(let v): try Task.checkCancellation(); return v
        case .failure: cache.withLock { if $0[name] == task { $0[name] = nil } }; try Task.checkCancellation(); throw Failure.missing(name)
        }
    }
}
