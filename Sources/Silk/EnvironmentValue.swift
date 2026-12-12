import Darwin
import Foundation
import Synchronization

protocol EnvironmentShell: Sendable {
    func run(executable: URL, arguments: [String], timeout: Duration) async throws -> String
}

struct LoginShell: EnvironmentShell {
    enum Failure: Error, Equatable { case timedOut, unsuccessful }

    func run(executable: URL, arguments: [String], timeout: Duration) async throws -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        // 持续排空管道，避免 shell 启动信息太多写满管道。后台子进程也可能持有写端，
        // 因此不等待 EOF，超时和 shell 自身的退出状态都要能独立结束这次读取。
        let reader = output.fileHandleForReading
        let fd = reader.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw Failure.unsuccessful }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        try process.run()
        defer {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            try? reader.close()
        }

        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw Failure.timedOut }
            let running = process.isRunning
            let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                bytes.append(contentsOf: buffer.prefix(n))
                continue
            }
            if n < 0, errno == EINTR { continue }
            if n < 0, errno != EAGAIN { throw Failure.unsuccessful }
            if !running { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard process.terminationStatus == 0, let text = String(data: bytes, encoding: .utf8) else {
            throw Failure.unsuccessful
        }
        return text
    }
}

final class EnvironmentValue: Sendable {
    static let shared = EnvironmentValue()

    enum Failure: LocalizedError, Equatable {
        case invalidName
        case missing(String)

        var errorDescription: String? {
            switch self {
            case .invalidName: "环境变量名不合法"
            case .missing(let name):
                "没有找到环境变量 \(name)。请确认它已在 shell 配置里 export，或者直接把 Key 写进配置文件"
            }
        }
    }

    private let environment: [String: String]?
    private let shell: any EnvironmentShell
    private let cache = Mutex<[String: Task<String, any Error>]>([:])

    init(environment: [String: String]? = nil, shell: any EnvironmentShell = LoginShell()) {
        self.environment = environment
        self.shell = shell
    }

    static func isValidName(_ name: String) -> Bool {
        name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil
    }

    func clearCache() {
        cache.withLock { $0.removeAll() }
    }

    func value(_ name: String) async throws -> String {
        guard Self.isValidName(name) else { throw Failure.invalidName }
        try Task.checkCancellation()
        // 多个窗口同时请求时复用同一次查询。只保留成功结果，重新载入配置后不复用旧任务。
        let task = cache.withLock { entries -> Task<String, any Error> in
            if let cached = entries[name] { return cached }
            let lookup = Task.detached(priority: .userInitiated) { [environment, shell] in
                let env = environment ?? ProcessInfo.processInfo.environment
                if let value = env[name], !value.isEmpty { return value }
                let path = env["SHELL"] ?? ""
                let executable = URL(filePath: path.isEmpty ? "/bin/zsh" : path)
                let args = ["-l", "-i", "-c", #"printenv "$1""#, "silk", name]
                var text = try await shell.run(executable: executable, arguments: args, timeout: .seconds(5))
                while text.last?.isNewline == true { text.removeLast() }
                guard !text.isEmpty else { throw Failure.missing(name) }
                return text
            }
            entries[name] = lookup
            return lookup
        }
        switch await task.result {
        case .success(let value):
            try Task.checkCancellation()
            return value
        case .failure:
            cache.withLock { if $0[name] == task { $0[name] = nil } }
            try Task.checkCancellation()
            throw Failure.missing(name)
        }
    }
}
