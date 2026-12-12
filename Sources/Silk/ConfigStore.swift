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

/// 引用展开与文件读写分离，所有值保留定义处的位置，便于校验和解析贴纸路径。
enum ConfigIncludes {
    static func load(_ main: URL, home: URL, resolve: (URL) -> URL, read: (URL) -> ParsedConfig?)
        -> (config: ParsedConfig, files: Set<URL>) {
        var result = ParsedConfig()
        var files = Set<URL>()
        var sections: [String: Int] = [:]

        func merge(_ table: ConfigTable) {
            // 数组项原样接在后面，由各类配置共用的合并规则处理重名、覆盖和隐藏。
            if table.array {
                result.tables.append(table)
            } else if let index = sections[table.name] {
                for (key, field) in table.fields.sorted(by: { $0.value.location.line < $1.value.location.line }) {
                    if result.tables[index].fields[key] == nil {
                        result.tables[index].fields[key] = field
                    } else {
                        let name = table.name.isEmpty ? key : "\(table.name).\(key)"
                        result.issues.append(field.location.issue("配置项 \(name) 重复，已保留第一次的设置"))
                    }
                }
            } else {
                sections[table.name] = result.tables.count
                result.tables.append(table)
            }
        }

        func visit(_ file: URL, from origin: ConfigLocation, optional: Bool, parents: Set<String>) {
            let real = resolve(file)
            guard !parents.contains(real.path) else {
                result.issues.append(origin.issue("config-file 循环引用了 \(file.lastPathComponent)"))
                return
            }
            guard parents.count <= 3 else {
                result.issues.append(origin.issue("config-file 最多可以引用 3 层"))
                return
            }
            // 可选文件即使暂不存在也要监视，链接本身和它的目标都可能被替换。
            files.insert(file)
            files.insert(real)
            guard let parsed = read(file) else {
                if !optional { result.issues.append(origin.issue("找不到引用的配置文件 \(file.lastPathComponent)")) }
                return
            }
            result.issues += parsed.issues
            if parsed.fatal { result.fatal = true }
            var include: ConfigField?
            for var table in parsed.tables {
                if let field = table.fields.removeValue(forKey: "config-file") {
                    if table.name.isEmpty { include = field }
                    else { result.issues.append(field.location.issue("config-file 只能写在顶层，放在所有表之前")) }
                }
                merge(table)
            }
            guard let include else { return }
            let paths: [String]
            switch include.value {
            case .string(let path): paths = [path]
            case .strings(let list): paths = list
            default:
                result.issues.append(include.location.issue("config-file 要填写文件路径或字符串数组"))
                return
            }
            for path in paths {
                let optional = path.hasPrefix("?")
                let name = optional ? String(path.dropFirst()) : path
                guard !name.isEmpty, !name.utf8.contains(0) else {
                    result.issues.append(include.location.issue("config-file 中的路径无效"))
                    continue
                }
                guard !name.contains("*"), !name.contains("?") else {
                    result.issues.append(include.location.issue("config-file 只接受具体文件路径，不支持通配符"))
                    continue
                }
                let target = name.hasPrefix("~/") ? home.appending(path: String(name.dropFirst(2)))
                    : URL(filePath: name, relativeTo: file.deletingLastPathComponent()).absoluteURL
                visit(target.standardizedFileURL, from: include.location, optional: optional, parents: parents.union([real.path]))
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
    let environment: EnvironmentValue
    let defaults: UserDefaults
    private let bundle: Bundle
    private(set) var config = SilkConfig()
    private(set) var issues: [ConfigIssue] = []
    private(set) var loadFailed = false
    private var hasLoaded = false
    private var issuesWindow: ConfigIssuesWindow?
    private var monitoring = false
    private var watchers: [String: DirectoryWatcher] = [:]
    private var watchedPaths = Set<String>()
    private var reloadTask: Task<Void, Never>?

    init(root: URL, defaults: UserDefaults = .standard, bundle: Bundle = .main,
         environment: EnvironmentValue = .shared) {
        self.environment = environment
        url = root.appending(path: "config.toml")
        self.defaults = defaults
        self.bundle = bundle
    }

    func start() {
        monitoring = true
        reload()
    }

    func stop() {
        monitoring = false
        watchers.values.forEach { $0.stop() }
        watchers.removeAll()
        watchedPaths.removeAll()
        reloadTask?.cancel()
    }

    isolated deinit { stop() }

    private func watch(_ files: Set<URL>) {
        watchedPaths.removeAll()
        var directories = Set<String>()
        for file in files {
            watchedPaths.insert(file.standardized.path)
            var components = [file.lastPathComponent]
            // FSEvents 无法监视尚未创建的目录。先从最近的上级目录接收事件，
            // 连同缺失的中间目录一起关注，整目录移入时也能重读并缩小监视范围。
            var directory = file.deletingLastPathComponent().standardized
            while directory.path != "/" {
                var isDirectory: ObjCBool = false
                if FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
                   isDirectory.boolValue { break }
                components.append(directory.lastPathComponent)
                directory.deleteLastPathComponent()
            }
            // 只规范化已存在的父目录。对不存在的整条路径调用 standardizedFileURL，
            // macOS 会在文件创建前后分别给出 /private/tmp 和 /tmp，导致第一次保存匹配不上。
            var path = directory.resolvingSymlinksInPath().standardizedFileURL
            directories.insert(path.path)
            for component in components.reversed() {
                path.append(component: component)
                watchedPaths.insert(path.path)
            }
        }
        for path in Set(watchers.keys).subtracting(directories) { watchers.removeValue(forKey: path)?.stop() }
        for path in directories where watchers[path] == nil {
            watchers[path] = DirectoryWatcher(url: URL(filePath: path)) { [weak self] paths, _ in
                guard let self, paths.contains(where: { self.watchedPaths.contains(URL(filePath: $0).standardizedFileURL.path) }) else { return }
                reloadTask?.cancel()
                reloadTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(300))
                    if !Task.isCancelled { self?.reload() }
                }
            }
        }
    }

    func reload(manual: Bool = false) {
        environment.clearCache()
        let builtins = read(Self.resource("default-config.toml", bundle: bundle))
        let (user, files) = ConfigIncludes.load(url, home: .homeDirectory, resolve: { $0.resolvingSymlinksInPath() },
                                                read: readUserFile)
        if monitoring { watch(files) }
        var problems = builtins.issues + user.issues
        loadFailed = user.fatal
        if !user.fatal || !hasLoaded {
            config = SilkConfig.load(builtins: builtins, user: user.fatal ? ParsedConfig() : user, issues: &problems)
            hasLoaded = true
        }
        let changed = problems != issues
        issues = problems
        NotificationCenter.default.post(name: .silkConfigDidChange, object: self)
        if issues.isEmpty { issuesWindow?.close() }
        else if manual || (monitoring && changed) { showIssues() }
    }

    private func readUserFile(_ file: URL) -> ParsedConfig? {
        let location = ConfigLocation(file: file, line: 1)
        let fm = FileManager.default
        guard fm.fileExists(atPath: file.path) else { return nil }
        let path = file.resolvingSymlinksInPath().path
        // 目录、设备、命名管道等既不能当文本读取，也不能修改权限。
        guard let attributes = try? fm.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular else {
            return ParsedConfig(issues: [location.issue("配置文件必须是普通文件")])
        }
        var parsed = read(file)
        do { try protect(file) }
        catch { parsed.issues.append(location.issue("无法收紧配置文件权限")) }
        return parsed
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
        func tighten(_ path: String, type: FileAttributeType, mode: Int) throws {
            let attributes = try fm.attributesOfItem(atPath: path)
            guard attributes[.type] as? FileAttributeType == type else { throw CocoaError(.fileReadUnknown) }
            let permissions = attributes[.posixPermissions] as? Int ?? 0
            if permissions & 0o077 != 0 {
                try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
            }
        }
        let real = file.resolvingSymlinksInPath()
        try tighten(real.path, type: .typeRegular, mode: 0o600)
        // 配置可引用任意路径，只在 Silk 自己的配置目录内收紧目录权限。
        let folder = url.deletingLastPathComponent()
        let root = folder.resolvingSymlinksInPath().path
        let directory = real.deletingLastPathComponent().path
        guard try fm.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory else { return }
        if directory == root || directory.hasPrefix(root + "/") {
            try tighten(directory, type: .typeDirectory, mode: 0o700)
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
