import Foundation
import Testing
@testable import Silk

@Suite struct ConfigParserTests {
    @Test func scalarsAndStringArrays() throws {
        let result = ConfigParser.parse("\u{FEFF}" + #"""
        # 标量
        1st-Key_A = "\"\\\n\t\r\u4E2D#文" # 注释
        path = 'a\b#c'
        files = ["a", 'b,c', "d]#e",]
        empty = []
        int = -12
        decimal = +1.2
        yes = true
        no = false
        """#)
        #expect(result.issues.isEmpty)
        let root = try #require(result.tables.first)
        #expect(root.name.isEmpty)
        #expect(root.fields["1st-Key_A"]?.value == .string("\"\\\n\t\r中#文"))
        #expect(root.fields["path"]?.value == .string(#"a\b#c"#))
        #expect(root.fields["files"]?.value == .strings(["a", "b,c", "d]#e"]))
        #expect(root.fields["empty"]?.value == .strings([]))
        #expect(root.fields["int"]?.value == .integer(-12))
        #expect(root.fields["decimal"]?.value == .decimal(1.2))
        #expect(root.fields["yes"]?.value == .bool(true))
        #expect(root.fields["no"]?.value == .bool(false))
    }

    @Test func multilineStringsAndLocations() throws {
        let source = #"""
        first = """
        你好，\
            世界\n# 还在字符串里
        """ # 注释
        second = '''a\b
        c'''''
        third = '''
        d'''
        last = "e"
        """#
        let file = URL(fileURLWithPath: "/tmp/silk/config.toml")
        let result = ConfigParser.parse(source.replacingOccurrences(of: "\n", with: "\r\n"), file: file)
        #expect(result.issues.isEmpty)
        let root = try #require(result.tables.first)
        #expect(root.fields["first"]?.value == .string("你好，世界\n# 还在字符串里\n"))
        #expect(root.fields["second"]?.value == .string("a\\b\nc''"))
        #expect(root.fields["third"]?.value == .string("d"))
        #expect(root.fields["last"]?.location == ConfigLocation(file: file, line: 9))
    }

    @Test func tablesKeepOrderAndArrayElementsAreIndependent() throws {
        let result = ConfigParser.parse("""
        [one] # 普通表
        [ one . nested ]
        [[two]]
        [[ other.entry ]]
        name = "a"
        [[other.entry]]
        name = "b"
        """)
        #expect(result.issues.isEmpty)
        #expect(result.tables.map(\.name) == ["", "one", "one.nested", "two", "other.entry", "other.entry"])
        #expect(result.tables.map(\.array) == [false, false, false, true, true, true])
        #expect(result.tables.compactMap { $0.fields["name"]?.value } == [.string("a"), .string("b")])
        #expect(result.tables.last?.location.line == 6)
    }

    @Test func recoveryAndDuplicates() throws {
        let result = ConfigParser.parse("""
        mode = split
        invalid
        k = "first"
        k = "second"
        [a]
        [a]
        ignored = 1
        [[broken]
        ignored = 2
        [b]
        valid = true
        """)
        #expect(!result.fatal)
        #expect(result.issues.map(\.location.line) == [1, 2, 4, 6, 8])
        #expect(result.issues.first?.message == "文字要加引号，例如 mode = \"split\"")
        #expect(result.tables.map(\.name) == ["", "a", "b"])
        #expect(result.tables.first?.fields["k"]?.value == .string("first"))
        #expect(result.tables.allSatisfy { $0.fields["ignored"] == nil })
        #expect(result.tables.last?.fields["valid"]?.value == .bool(true))
    }

    @Test(arguments: [
        "k = [1, 2]", "k = ['a',\n'b']", "k = { a = 1 }", "k.x = 1", "'k' = 1",
        "k = 2026-11-22", "k = 01", "k = .5", "k = 5.", #"k = "\uD800""#, #"k = "\y""#,
    ])
    func unsupportedSyntax(_ source: String) {
        let result = ConfigParser.parse(source + "\nvalid = true")
        #expect(result.issues.first?.message == "暂不支持这种写法")
        #expect(result.tables.first?.fields["k"] == nil)
        #expect(result.tables.first?.fields["valid"]?.value == .bool(true))
    }

    @Test(arguments: ["[[a]]\n[a.b]", "a = 1\n[a]", "[a]\n[[a]]", "[a.b]\n[[a]]", "[a]\nb = 1\n[a.b]"])
    func conflictingTableTypes(_ source: String) {
        let result = ConfigParser.parse(source + "\nignored = 1")
        #expect(result.issues.count == 1)
        #expect(result.tables.allSatisfy { $0.fields["ignored"] == nil })
    }

    @Test(arguments: ["'''", "\"\"\""])
    func unclosedMultilineStringDiscardsTheFile(_ delimiter: String) {
        let result = ConfigParser.parse("n = 1\nprompt = \(delimiter)\n[other]\nk = 2")
        #expect(result.fatal)
        #expect(result.issues.map(\.location.line) == [2])
        #expect(result.tables.isEmpty)
    }

    @Test func diagnosticsNeverEchoValues() {
        let result = ConfigParser.parse("api-key = sk-example\napi-key = 'sk-example'\napi-key = 'sk-example'")
        #expect(result.issues.count == 2)
        #expect(result.issues.allSatisfy { !$0.message.contains("sk-example") })
    }
}
