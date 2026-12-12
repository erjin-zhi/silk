import Foundation
import Testing
@testable import Silk

@Suite struct EnvironmentValueTests {
    private actor ShellSpy: EnvironmentShell {
        struct Call: Sendable {
            var executable: URL
            var arguments: [String]
            var timeout: Duration
        }
        private(set) var calls: [Call] = []
        let result: Result<String, LoginShell.Failure>

        init(_ result: Result<String, LoginShell.Failure> = .success("example\n")) {
            self.result = result
        }

        func run(executable: URL, arguments: [String], timeout: Duration) async throws -> String {
            calls.append(Call(executable: executable, arguments: arguments, timeout: timeout))
            return try result.get()
        }
    }

    @Test func 拒绝非法变量名且不执行命令() async {
        #expect(EnvironmentValue.isValidName("_TEST_2"))
        let shell = ShellSpy()
        let env = EnvironmentValue(environment: [:], shell: shell)
        for name in ["", "$KEY", "KEY A", "1KEY", "KEY;id", "中文", "KEY\n"] {
            #expect(!EnvironmentValue.isValidName(name))
            await #expect(throws: EnvironmentValue.Failure.invalidName) {
                try await env.value(name)
            }
        }
        let calls = await shell.calls
        #expect(calls.isEmpty)
    }

    @Test func 进程自带变量时不启动登录环境() async throws {
        let shell = ShellSpy()
        let env = EnvironmentValue(environment: ["SILK_TEST_KEY": "from-process"], shell: shell)
        let value = try await env.value("SILK_TEST_KEY")
        #expect(value == "from-process")
        let calls = await shell.calls
        #expect(calls.isEmpty)
    }

    @MainActor @Test func 并发请求共用查询_重载清缓存但不主动查询() async throws {
        let dir = TempDir()
        let shell = ShellSpy(.success("example\r\n"))
        let env = EnvironmentValue(environment: ["SHELL": "/bin/bash"], shell: shell)
        let store = ConfigStore(root: dir.url, environment: env)
        async let first = env.value("SILK_TEST_KEY")
        async let second = env.value("SILK_TEST_KEY")
        let values = try await [first, second]
        #expect(values == ["example", "example"])
        _ = try await env.value("SILK_TEST_KEY")
        store.reload()
        let calls = await shell.calls
        #expect(calls.count == 1)
        let call = try #require(calls.first)
        #expect(call.executable.path == "/bin/bash")
        #expect(call.arguments == ["-l", "-i", "-c", #"printenv "$1""#, "silk", "SILK_TEST_KEY"])
        #expect(call.timeout == .seconds(5))
        _ = try await env.value("SILK_TEST_KEY")
        let count = await shell.calls.count
        #expect(count == 2)
    }

    @Test func 空输出超时和失败均不缓存且提供中文提示() async {
        for shell in [ShellSpy(.success("\n")), ShellSpy(.failure(.timedOut)), ShellSpy(.failure(.unsuccessful))] {
            let env = EnvironmentValue(environment: ["SHELL": ""], shell: shell)
            await #expect(throws: EnvironmentValue.Failure.missing("KEY")) {
                try await env.value("KEY")
            }
            _ = try? await env.value("KEY")
            let calls = await shell.calls
            #expect(calls.count == 2)
            #expect(calls.first?.executable.path == "/bin/zsh")
        }
        #expect(EnvironmentValue.Failure.missing("KEY").localizedDescription.contains("没有找到环境变量 KEY"))
    }

    @Test func 子进程仅取标准输出并实际检查退出码和超时() async throws {
        // 不启动登录 shell，不读取用户的启动脚本。
        let shell = LoginShell()
        let sh = URL(filePath: "/bin/sh")
        let value = try await shell.run(
            executable: sh, arguments: ["-c", "echo err >&2; echo ok"], timeout: .seconds(2)
        )
        #expect(value == "ok\n")
        await #expect(throws: LoginShell.Failure.unsuccessful) {
            try await shell.run(executable: sh, arguments: ["-c", "echo ok; exit 1"], timeout: .seconds(2))
        }
        await #expect(throws: LoginShell.Failure.timedOut) {
            try await shell.run(executable: sh, arguments: ["-c", "exec /bin/sleep 5"], timeout: .milliseconds(100))
        }
    }
}
