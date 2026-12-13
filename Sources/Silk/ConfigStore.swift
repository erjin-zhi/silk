import AppKit

extension Notification.Name { static let silkConfigDidChange = Notification.Name("SilkConfigDidChange") }

extension ConfigIssue {
    func text(relativeTo main: URL) -> String {
        var prefix = ""
        if let file = location.file, file.standardizedFileURL.path != main.standardizedFileURL.path {
            let dir = main.deletingLastPathComponent().standardizedFileURL.path + "/", path = file.standardizedFileURL.path
            prefix = (path.hasPrefix(dir) ? String(path.dropFirst(dir.count)) : (path as NSString).abbreviatingWithTildeInPath) + " "
        }
        return "\(prefix)第 \(location.line) 行：\(message)"
    }
}

enum ConfigIncludes {
    static func load(_ main: URL, home: URL, resolve: (URL) -> URL, read: (URL) -> ParsedConfig?) -> (config: ParsedConfig, files: Set<URL>) {
        var result = ParsedConfig(), files = Set<URL>(), sections: [String: Int] = [:]
        func merge(_ table: ConfigTable) {
            if table.array { result.tables.append(table) }
            else if let idx = sections[table.name] {
                for (k, field) in table.fields.sorted(by: { $0.value.location.line < $1.value.location.line }) {
                    if result.tables[idx].fields[k] == nil { result.tables[idx].fields[k] = field }
                    else { result.issues.append(field.location.issue("配置项 \(table.name.isEmpty ? k : "\(table.name).\(k)") 重复，已保留第一次的设置")) }
                }
            } else { sections[table.name] = result.tables.count; result.tables.append(table) }
        }
        func visit(_ file: URL, from origin: ConfigLocation, optional: Bool, parents: Set<String>) {
            let real = resolve(file)
            guard !parents.contains(real.path) else { result.issues.append(origin.issue("config-file 循环引用了 \(file.lastPathComponent)")); return }
            guard parents.count <= 3 else { result.issues.append(origin.issue("config-file 最多可以引用 3 层")); return }
            files.insert(file); files.insert(real)
            guard let parsed = read(file) else { if !optional { result.issues.append(origin.issue("找不到引用的配置文件 \(file.lastPathComponent)")) }; return }
            result.issues += parsed.issues; if parsed.fatal { result.fatal = true }
            var include: ConfigField?
            for var table in parsed.tables {
                if let f = table.fields.removeValue(forKey: "config-file") {
                    if table.name.isEmpty { include = f } else { result.issues.append(f.location.issue("config-file 只能写在顶层，放在所有表之前")) }
                }
                merge(table)
            }
            guard let include else { return }
            let paths: [String]
            switch include.value {
            case .string(let p): paths = [p]; case .strings(let l): paths = l
            default: result.issues.append(include.location.issue("config-file 要填写文件路径或字符串数组")); return
            }
            for path in paths {
                let opt = path.hasPrefix("?"), name = opt ? String(path.dropFirst()) : path
                guard !name.isEmpty, !name.utf8.contains(0) else { result.issues.append(include.location.issue("config-file 中的路径无效")); continue }
                guard !name.contains("*"), !name.contains("?") else { result.issues.append(include.location.issue("config-file 只接受具体文件路径，不支持通配符")); continue }
                let target = name.hasPrefix("~/") ? home.appending(path: String(name.dropFirst(2))) : URL(filePath: name, relativeTo: file.deletingLastPathComponent()).absoluteURL
                visit(target.standardizedFileURL, from: include.location, optional: opt, parents: parents.union([real.path]))
            }
        }
        visit(main, from: ConfigLocation(file: main, line: 1), optional: true, parents: [])
        return (result, files)
    }
}

@MainActor
final class ConfigStore: NSObject {
    static let shared: ConfigStore = {
        let env = ProcessInfo.processInfo.environment
        let defaults = env["SILK_PROFILE"].flatMap { $0.isEmpty ? nil : UserDefaults(suiteName: "com.erjinzhi.silk.profile.\($0)") }
        return ConfigStore(root: directory(environment: env), defaults: defaults ?? .standard)
    }()

    static func directory(environment: [String: String], home: URL = .homeDirectory) -> URL {
        let root = (environment["XDG_CONFIG_HOME"].flatMap { $0.hasPrefix("/") ? URL(filePath: $0) : nil } ?? home.appending(path: ".config")).appending(path: "silk")
        return environment["SILK_PROFILE"].flatMap { $0.isEmpty ? nil : root.appending(path: "profiles").appending(component: $0) } ?? root
    }

    static func resource(_ name: String, bundle: Bundle = .main) -> URL {
        bundle.url(forResource: name, withExtension: nil, subdirectory: "Config")
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources/Config/\(name)")
    }

    private static var builtinCache: [URL: ParsedConfig] = [:]
    let url: URL, environment: EnvironmentValue, defaults: UserDefaults
    private let bundle: Bundle
    private(set) var config = SilkConfig(), issues: [ConfigIssue] = [], loadFailed = false
    private var hasLoaded = false, issuesWindow: ConfigIssuesWindow?, monitoring = false
    private var watchers: [String: DirectoryWatcher] = [:], watchedPaths = Set<String>(), reloadTask: Task<Void, Never>?

    init(root: URL, defaults: UserDefaults = .standard, bundle: Bundle = .main, environment: EnvironmentValue = .shared) {
        self.environment = environment; url = root.appending(path: "config.toml"); self.defaults = defaults; self.bundle = bundle
    }
    func start() { monitoring = true; reload() }
    func stop() { monitoring = false; watchers.values.forEach { $0.stop() }; watchers.removeAll(); watchedPaths.removeAll(); reloadTask?.cancel() }
    isolated deinit { stop() }

    private func watch(_ files: Set<URL>) {
        watchedPaths.removeAll(); var dirs = Set<String>()
        for file in files {
            watchedPaths.insert(file.standardized.path)
            var parts = [file.lastPathComponent], dir = file.deletingLastPathComponent().standardized
            while dir.path != "/" {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue { break }
                parts.append(dir.lastPathComponent); dir.deleteLastPathComponent()
            }
            var path = dir.resolvingSymlinksInPath().standardizedFileURL; dirs.insert(path.path)
            for c in parts.reversed() { path.append(component: c); watchedPaths.insert(path.path) }
        }
        for path in Set(watchers.keys).subtracting(dirs) { watchers.removeValue(forKey: path)?.stop() }
        for path in dirs where watchers[path] == nil {
            watchers[path] = DirectoryWatcher(url: URL(filePath: path)) { [weak self] paths, _ in
                guard let self, paths.contains(where: { self.watchedPaths.contains(URL(filePath: $0).standardizedFileURL.path) }) else { return }
                reloadTask?.cancel()
                reloadTask = Task { [weak self] in try? await Task.sleep(for: .milliseconds(300)); if !Task.isCancelled { self?.reload() } }
            }
        }
    }

    func reload(manual: Bool = false) {
        environment.clearCache()
        let builtinURL = Self.resource("default-config.toml", bundle: bundle)
        let builtins = Self.builtinCache[builtinURL] ?? { let p = read(builtinURL); Self.builtinCache[builtinURL] = p; return p }()
        let (user, files) = ConfigIncludes.load(url, home: .homeDirectory, resolve: { $0.resolvingSymlinksInPath() }, read: readUserFile)
        if monitoring { watch(files) }
        var problems = builtins.issues + user.issues; loadFailed = user.fatal
        if !user.fatal || !hasLoaded { config = SilkConfig.load(builtins: builtins, user: user.fatal ? ParsedConfig() : user, issues: &problems); hasLoaded = true }
        let changed = problems != issues; issues = problems
        NotificationCenter.default.post(name: .silkConfigDidChange, object: self)
        if issues.isEmpty { issuesWindow?.close() } else if manual || (monitoring && changed) { showIssues() }
    }

    private func readUserFile(_ file: URL) -> ParsedConfig? {
        let loc = ConfigLocation(file: file, line: 1), fm = FileManager.default
        guard fm.fileExists(atPath: file.path) else { return nil }
        guard let attrs = try? fm.attributesOfItem(atPath: file.resolvingSymlinksInPath().path), attrs[.type] as? FileAttributeType == .typeRegular else {
            return ParsedConfig(issues: [loc.issue("配置文件必须是普通文件")])
        }
        var parsed = read(file); do { try protect(file) } catch { parsed.issues.append(loc.issue("无法收紧配置文件权限")) }; return parsed
    }

    private func read(_ file: URL) -> ParsedConfig {
        do { return ConfigParser.parse(try String(contentsOf: file, encoding: .utf8), file: file) }
        catch { return ParsedConfig(issues: [ConfigLocation(file: file, line: 1).issue("无法读取配置文件，请检查权限和 UTF-8 编码")], fatal: true) }
    }

    private func protect(_ file: URL) throws {
        let fm = FileManager.default
        func tighten(_ path: String, type: FileAttributeType, mode: Int) throws {
            let a = try fm.attributesOfItem(atPath: path); guard a[.type] as? FileAttributeType == type else { throw CocoaError(.fileReadUnknown) }
            if (a[.posixPermissions] as? Int ?? 0) & 0o077 != 0 { try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: path) }
        }
        let real = file.resolvingSymlinksInPath(); try tighten(real.path, type: .typeRegular, mode: 0o600)
        let folder = url.deletingLastPathComponent(), root = folder.resolvingSymlinksInPath().path, dir = real.deletingLastPathComponent().path
        guard try fm.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory else { return }
        if dir == root || dir.hasPrefix(root + "/") { try tighten(dir, type: .typeDirectory, mode: 0o700) }
    }

    func ensureConfig() throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Data(contentsOf: Self.resource("config-template.toml", bundle: bundle)).write(to: url, options: .withoutOverwriting)
        }
        try protect(url)
    }

    func append(_ text: String) throws {
        try ensureConfig()
        let h = try FileHandle(forUpdating: url); defer { try? h.close() }
        var sep = ""
        let len = try h.seekToEnd()
        if len > 0 { try h.seek(toOffset: len - 1); sep = try h.read(upToCount: 1)?.first == 10 ? "\n" : "\n\n"; try h.seekToEnd() }
        try h.write(contentsOf: Data((sep + text + (text.hasSuffix("\n") ? "" : "\n")).utf8)); reload()
    }

    func defaultCopy() throws -> URL {
        let fm = FileManager.default, dir = fm.temporaryDirectory.appending(path: "Silk-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let copy = dir.appending(path: "default-config.toml")
        try fm.copyItem(at: Self.resource(copy.lastPathComponent, bundle: bundle), to: copy)
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: copy.path); return copy
    }

    func openConfig() { do { try ensureConfig(); openInEditor(url) } catch { NSApp.presentError(error) } }
    func openDefaults() { do { openInEditor(try defaultCopy()) } catch { NSApp.presentError(error) } }
    private func openInEditor(_ file: URL) {
        let ws = NSWorkspace.shared
        if let app = ws.urlForApplication(toOpen: file) ?? ws.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") {
            ws.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else { ws.open(file) }
    }
    func showIssues() {
        guard !issues.isEmpty else { return }
        if issuesWindow == nil { issuesWindow = ConfigIssuesWindow { [weak self] in self?.openConfig() } }
        issuesWindow?.show(issues.map { $0.text(relativeTo: url) })
    }
}
