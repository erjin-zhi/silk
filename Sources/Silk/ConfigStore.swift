import AppKit

extension Notification.Name {
    static let silkConfigDidChange = Notification.Name("SilkConfigDidChange")
}

extension ConfigIssue {
    func text(relativeTo main: URL) -> String {
        var prefix = ""
        if let file = location.file, file.standardizedFileURL.path != main.standardizedFileURL.path {
            let directory = main.deletingLastPathComponent().standardizedFileURL.path + "/"
            let path = file.standardizedFileURL.path
            let name = path.hasPrefix(directory) ? String(path.dropFirst(directory.count))
                : (path as NSString).abbreviatingWithTildeInPath
            prefix = name + " "
        }
        return "\(prefix)第 \(location.line) 行：\(message)"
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
        let base = environment["XDG_CONFIG_HOME"].flatMap { $0.hasPrefix("/") ? URL(filePath: $0) : nil }
            ?? home.appending(path: ".config")
        let root = base.appending(path: "silk")
        guard let profile = environment["SILK_PROFILE"], !profile.isEmpty else { return root }
        return root.appending(path: "profiles").appending(component: profile)
    }

    static func resource(_ name: String, bundle: Bundle = .main) -> URL {
        // swift run 和 swift test 没有 .app 资源目录。
        bundle.url(forResource: name, withExtension: nil, subdirectory: "Config")
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appending(path: "Resources/Config/\(name)")
    }

    let url: URL
    let defaults: UserDefaults
    private let bundle: Bundle
    private(set) var config = SilkConfig()
    private(set) var issues: [ConfigIssue] = []
    private var hasLoaded = false
    private var issuesWindow: ConfigIssuesWindow?
    private var watcher: DirectoryWatcher?
    private var reloadTask: Task<Void, Never>?

    init(root: URL, defaults: UserDefaults = .standard, bundle: Bundle = .main) {
        url = root.appending(path: "config.toml")
        self.defaults = defaults
        self.bundle = bundle
    }

    func start() {
        stop()
        let file = url.standardizedFileURL
        watcher = DirectoryWatcher(url: file.deletingLastPathComponent()) { [weak self] paths, _ in
            guard paths.contains(where: { URL(filePath: $0).standardizedFileURL.path == file.path }) else { return }
            self?.reloadTask?.cancel()
            self?.reloadTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                if !Task.isCancelled { self?.reload() }
            }
        }
        reload()
    }

    func stop() {
        watcher?.stop()
        watcher = nil
        reloadTask?.cancel()
    }

    isolated deinit { stop() }

    func reload(manual: Bool = false) {
        let builtins = read(Self.resource("default-config.toml", bundle: bundle))
        var user = ParsedConfig()
        if FileManager.default.fileExists(atPath: url.path) {
            user = read(url)
            do { try protect(url) }
            catch { user.issues.append(ConfigLocation(file: url, line: 1).issue("无法收紧配置文件权限")) }
        }

        var problems = builtins.issues + user.issues
        if !user.fatal || !hasLoaded {
            config = SilkConfig.load(builtins: builtins, user: user.fatal ? ParsedConfig() : user, issues: &problems)
            hasLoaded = true
        }
        let changed = problems != issues
        issues = problems
        NotificationCenter.default.post(name: .silkConfigDidChange, object: self)
        if issues.isEmpty { issuesWindow?.close() }
        else if manual || (watcher != nil && changed) { showIssues() }
    }

    private func read(_ file: URL) -> ParsedConfig {
        do {
            return ConfigParser.parse(try String(contentsOf: file, encoding: .utf8), file: file)
        } catch {
            let issue = ConfigLocation(file: file, line: 1).issue("无法读取配置文件，请检查权限和 UTF-8 编码")
            return ParsedConfig(issues: [issue], fatal: true)
        }
    }

    private func protect(_ file: URL) throws {
        let fm = FileManager.default
        for (target, mode) in [(file.deletingLastPathComponent(), 0o700), (file, 0o600)] {
            let path = target.resolvingSymlinksInPath().path
            let permissions = try fm.attributesOfItem(atPath: path)[.posixPermissions] as? Int ?? 0
            if permissions & 0o077 != 0 {
                try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
            }
        }
    }

    /// 只在首次打开时创建，避免覆盖编辑器刚写好的配置。
    func ensureConfig() throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            let skeleton = try Data(contentsOf: Self.resource("config-template.toml", bundle: bundle))
            try skeleton.write(to: url, options: .withoutOverwriting)
        }
        try protect(url)
    }

    /// 不经过解析或序列化，原文件即便含 BOM、CRLF 或没有末尾换行也逐字节保留。
    func append(_ text: String) throws {
        try ensureConfig()
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let length = try handle.seekToEnd()
        var separator = ""
        if length > 0 {
            try handle.seek(toOffset: length - 1)
            separator = try handle.read(upToCount: 1)?.first == 10 ? "\n" : "\n\n"
            try handle.seekToEnd()
        }
        try handle.write(contentsOf: Data((separator + text + (text.hasSuffix("\n") ? "" : "\n")).utf8))
        reload()
    }

    func defaultCopy() throws -> URL {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appending(path: "Silk-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let copy = dir.appending(path: "default-config.toml")
        try fm.copyItem(at: Self.resource(copy.lastPathComponent, bundle: bundle), to: copy)
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: copy.path)
        return copy
    }

    func openConfig() {
        do {
            try ensureConfig()
            openInEditor(url)
        } catch { NSApp.presentError(error) }
    }

    func openDefaults() {
        do { openInEditor(try defaultCopy()) }
        catch { NSApp.presentError(error) }
    }

    private func openInEditor(_ file: URL) {
        let workspace = NSWorkspace.shared
        if let app = workspace.urlForApplication(toOpen: file)
            ?? workspace.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") {
            workspace.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            workspace.open(file)
        }
    }

    func showIssues() {
        guard !issues.isEmpty else { return }
        if issuesWindow == nil { issuesWindow = ConfigIssuesWindow { [weak self] in self?.openConfig() } }
        issuesWindow?.show(issues.map { $0.text(relativeTo: url) })
    }
}
