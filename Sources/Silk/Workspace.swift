import AppKit
import UniformTypeIdentifiers

enum MarkdownFiles {
    static let extensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "mdwn", "mdtxt", "mdtext", "mdx", "rmd", "qmd"]
    static let contentTypes: [UTType] = [.plainText, .folder] + extensions.compactMap { UTType(filenameExtension: $0) }
    static let skippedDirectories: Set<String> = ["node_modules", "bower_components", "jspm_packages", "site-packages", ".pnpm-store", ".git", ".build", "deriveddata", "pods", "carthage", "__pycache__", ".venv", "venv", ".tox", ".next", ".nuxt", "target"]
    static let packageExtensions: Set<String> = ["app", "bundle", "framework", "xcodeproj", "xcworkspace", "xcassets", "photoslibrary", "plugin", "kext", "xcarchive"]

    static func isSkippedDirectory<S: StringProtocol>(_ name: S) -> Bool {
        var base = name.lowercased(); if base.hasSuffix(".nosync") { base.removeLast(7) }
        if let sp = base.lastIndex(of: " ") {
            let tail = base[base.index(after: sp)...]
            if (1...2).contains(tail.count), tail.allSatisfy(\.isASCII), tail.allSatisfy(\.isNumber) { base = String(base[..<sp]) }
        }
        return skippedDirectories.contains(base)
    }

    static func isPackageName(_ name: Substring) -> Bool {
        name.lastIndex(of: ".").map { packageExtensions.contains(name[name.index(after: $0)...].lowercased()) } ?? false
    }

    nonisolated static func isMarkdownCName(_ ptr: UnsafePointer<CChar>, length: Int) -> Bool {
        guard length >= 3, ptr[0] != 0x2E else { return false }
        var dot = length - 1; while dot > 0 && ptr[dot] != 0x2E { dot -= 1 }
        let extLen = length - dot - 1; guard dot > 0, extLen >= 2, extLen <= 8 else { return false }
        if extLen == 2 { return (UInt8(bitPattern: ptr[dot + 1]) | 0x20) == 0x6D && (UInt8(bitPattern: ptr[dot + 2]) | 0x20) == 0x64 }
        var lower = [UInt8](repeating: 0, count: extLen)
        for i in 0..<extLen { let ch = UInt8(bitPattern: ptr[dot + 1 + i]); lower[i] = (ch >= 0x41 && ch <= 0x5A) ? ch | 0x20 : ch }
        return extensions.contains(String(decoding: lower, as: UTF8.self))
    }

    static func paths(_ paths: Set<String>, mention url: URL) -> Bool { paths.contains(url.path) || canonicalPath(of: url).map(paths.contains) == true }
    static func canonicalPath(of url: URL) -> String? { guard let r = realpath(url.path, nil) else { return nil }; defer { free(r) }; return String(cString: r) }
    static var defaultAppTypes: [UTType] {
        var out: [UTType] = []
        for t in ["md", "markdown"].compactMap({ UTType(filenameExtension: $0) }) where !t.isDynamic && !out.contains(t) { out.append(t) }
        return out
    }
    static func isDefaultApp(_ app: URL) -> Bool { let t = defaultAppTypes; return !t.isEmpty && t.allSatisfy { isDefaultApp(app, for: $0) } }
    static func isDefaultApp(_ app: URL, for type: UTType) -> Bool {
        guard let cur = NSWorkspace.shared.urlForApplication(toOpen: type) else { return false }
        if let id = Bundle(url: app)?.bundleIdentifier, let curID = Bundle(url: cur)?.bundleIdentifier { return id == curID }
        return cur.standardizedFileURL.resolvingSymlinksInPath() == app.standardizedFileURL.resolvingSymlinksInPath()
    }
    static func isMarkdown(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }
}

final class FileNode: Sendable {
    let url: URL, name: String, isDirectory: Bool, children: [FileNode]
    init(url: URL, isDirectory: Bool, children: [FileNode] = []) {
        self.url = url.standardizedFileURL; self.name = url.lastPathComponent; self.isDirectory = isDirectory; self.children = children
    }
    private init(standardizedURL: URL, name: String, isDirectory: Bool, children: [FileNode] = []) {
        self.url = standardizedURL; self.name = name; self.isDirectory = isDirectory; self.children = children
    }
    var allFiles: [FileNode] { isDirectory ? children.flatMap(\.allFiles) : [self] }

    nonisolated static func scan(_ root: URL) -> FileNode {
        let rootPath = root.standardizedFileURL.path
        var found: [String] = [], budget = 300_000
        guard let cRoot = strdup(rootPath) else { return FileNode(url: root, isDirectory: true) }
        defer { free(cRoot) }
        var roots: [UnsafeMutablePointer<CChar>?] = [cRoot, nil]
        guard let fts = fts_open(&roots, FTS_PHYSICAL | FTS_NOCHDIR | FTS_NOSTAT, nil) else { return FileNode(url: root, isDirectory: true) }
        defer { fts_close(fts) }
        while let e = fts_read(fts) {
            budget -= 1; if budget <= 0 { break }
            let level = Int(e.pointee.fts_level); guard level > 0 else { continue }
            let info = Int32(e.pointee.fts_info), nameLen = Int(e.pointee.fts_namelen)
            let base = e.pointee.fts_path.advanced(by: Int(e.pointee.fts_pathlen) - nameLen)
            if info == FTS_D {
                if base[0] == 0x2E || level >= 16 { fts_set(fts, e, FTS_SKIP) }
                else { let n = String(cString: base); if MarkdownFiles.isSkippedDirectory(n) || MarkdownFiles.isPackageName(n[...]) { fts_set(fts, e, FTS_SKIP) } }
            } else if (info == FTS_F || info == FTS_NSOK || info == FTS_SL), MarkdownFiles.isMarkdownCName(base, length: nameLen) {
                found.append(String(cString: e.pointee.fts_path))
            }
        }
        return buildTree(root: rootPath, files: found)
    }

    nonisolated private static func buildTree(root: String, files: [String]) -> FileNode {
        final class Folder { var folders: [String: Folder] = [:]; var files: [(path: String, name: String)] = [] }
        let top = Folder(), prefixCount = root.count + (root.hasSuffix("/") ? 0 : 1)
        for path in files {
            let parts = path.dropFirst(prefixCount).split(separator: "/"); guard let fileName = parts.last else { continue }
            var cur = top
            for part in parts.dropLast() { let k = String(part); cur = cur.folders[k] ?? { let f = Folder(); cur.folders[k] = f; return f }() }
            cur.files.append((path, String(fileName)))
        }
        let order: (String, String) -> Bool = { $0.localizedStandardCompare($1) == .orderedAscending }
        func make(_ folder: Folder, path: String) -> [FileNode] {
            let sep = path == "/" ? "" : "/"
            let dirs = folder.folders.keys.sorted(by: order).map { n -> FileNode in
                let sub = path + sep + n
                return FileNode(standardizedURL: URL(fileURLWithPath: sub, isDirectory: true), name: n, isDirectory: true, children: make(folder.folders[n]!, path: sub))
            }
            return dirs + folder.files.sorted { order($0.name, $1.name) }.map { FileNode(standardizedURL: URL(fileURLWithPath: $0.path, isDirectory: false), name: $0.name, isDirectory: false) }
        }
        let clean = root.hasSuffix("/") && root.count > 1 ? String(root.dropLast()) : root, rootURL = URL(fileURLWithPath: clean, isDirectory: true)
        return FileNode(standardizedURL: rootURL, name: rootURL.lastPathComponent, isDirectory: true, children: make(top, path: clean))
    }
}

@MainActor
final class Workspace {
    let root: URL
    private(set) var tree: FileNode, files: [FileNode] = []
    private(set) var hasScanned = false
    var showsFolder = false
    private struct Observer {
        let treeChanged: () -> Void
        let filesChanged: (Set<String>) -> Void
    }
    private var observers: [ObjectIdentifier: Observer] = [:]
    private var watcher: DirectoryWatcher?, rescanTask: Task<Void, Never>?, rescanPending = false

    init(root: URL) { self.root = root.standardizedFileURL; self.tree = FileNode(url: root, isDirectory: true) }
    // 同一根目录的标签页共用文件树和 FSEvents，最后一个关闭时才停止监听。
    func observe(_ owner: AnyObject, treeChanged: @escaping () -> Void, filesChanged: @escaping (Set<String>) -> Void) {
        observers[ObjectIdentifier(owner)] = Observer(treeChanged: treeChanged, filesChanged: filesChanged)
        guard observers.count == 1 else { return }
        rescan(immediately: true)
        watcher = DirectoryWatcher(url: root) { [weak self] paths, structural in
            guard let self else { return }
            let changed = Set(paths)
            for observer in self.observers.values { observer.filesChanged(changed) }
            if structural { self.rescan(immediately: false) }
        }
    }
    func stopObserving(_ owner: AnyObject) {
        observers.removeValue(forKey: ObjectIdentifier(owner))
        guard observers.isEmpty else { return }
        watcher?.stop(); watcher = nil; rescanTask?.cancel(); rescanTask = nil
    }
    func contains(_ url: URL) -> Bool { Self.contains(url, in: root) }
    static func contains(_ url: URL, in root: URL) -> Bool { url.standardizedFileURL.path.hasPrefix(root.path.hasSuffix("/") ? root.path : root.path + "/") }
    func relativePath(of url: URL) -> String {
        let path = url.standardizedFileURL.path, prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : url.lastPathComponent
    }
    var defaultFile: URL? { let top = tree.children.filter { !$0.isDirectory }; return (top.first { $0.name.lowercased().hasPrefix("readme") } ?? top.first ?? files.first)?.url }
    func resolveWikiLink(_ name: String, from current: URL?) -> URL? { Self.resolveWikiLink(name, from: current, root: root, files: files.map(\.url)) }

    nonisolated static func resolveWikiLink(_ name: String, from current: URL?, root: URL, files: [URL]) -> URL? {
        var target = name.trimmingCharacters(in: .whitespaces).lowercased()
        while target.hasPrefix("/") { target.removeFirst() }
        if MarkdownFiles.isMarkdown(URL(fileURLWithPath: target)) { target = (target as NSString).deletingPathExtension }
        guard !target.isEmpty else { return nil }
        let prefix = root.standardizedFileURL.path.hasSuffix("/") ? root.standardizedFileURL.path : root.standardizedFileURL.path + "/"
        let rel: (URL) -> String = { let p = $0.standardizedFileURL.path; return p.hasPrefix(prefix) ? String(p.dropFirst(prefix.count)) : $0.lastPathComponent }
        let curDir = current?.deletingLastPathComponent().standardizedFileURL.path
        return files.filter { let p = (rel($0).lowercased() as NSString).deletingPathExtension; return p == target || p.hasSuffix("/" + target) }
            .min { a, b in
                let an = a.deletingLastPathComponent().standardizedFileURL.path == curDir, bn = b.deletingLastPathComponent().standardizedFileURL.path == curDir
                if an != bn { return an }
                let ra = rel(a), rb = rel(b), da = ra.split(separator: "/").count, db = rb.split(separator: "/").count
                return da != db ? da < db : ra < rb
            }
    }

    private func rescan(immediately: Bool) {
        if rescanTask != nil && !immediately { rescanPending = true; return }
        let root = root
        rescanTask = Task { [weak self] in
            if !immediately { try? await Task.sleep(for: .milliseconds(250)) }
            let tree = await Task.detached(priority: .userInitiated) { FileNode.scan(root) }.value
            guard let self, !Task.isCancelled else { return }
            self.tree = tree; self.files = tree.allFiles; self.rescanTask = nil; self.hasScanned = true
            for observer in self.observers.values { observer.treeChanged() }
            if self.rescanPending { self.rescanPending = false; self.rescan(immediately: false) }
        }
    }
}

@MainActor
final class DirectoryWatcher {
    private var stream: FSEventStreamRef?, handler: @MainActor ([String], Bool) -> Void
    init(url: URL, handler: @escaping @MainActor ([String], Bool) -> Void) {
        self.handler = handler
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let w = Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue(), list = (unsafeBitCast(paths, to: NSArray.self) as? [String]) ?? []
            let mask = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagMustScanSubDirs)
            MainActor.assumeIsolated { w.handler(list, (0..<count).contains { flags[$0] & mask != 0 }) }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(nil, cb, &ctx, [url.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.1, flags) else { return }
        FSEventStreamSetDispatchQueue(s, .main); FSEventStreamStart(s); stream = s
    }
    func stop() { guard let s = stream else { return }; FSEventStreamStop(s); FSEventStreamInvalidate(s); FSEventStreamRelease(s); stream = nil }
}
