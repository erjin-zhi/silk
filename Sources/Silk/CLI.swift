import AppKit
import WebKit

@MainActor
enum SilkCLI {
    static let usage = """
    silk --version
    silk templates [--json]
    silk export INPUT.md|--stdin -o OUTPUT.{png,jpg,jpeg,html,pdf,docx} [--template NAME] [--force]
    silk preview INPUT.md|--stdin -o THUMB.{png,jpg,jpeg} [--template NAME] [--force]
    silk check INPUT.md|--stdin [--template NAME]
    """

    nonisolated static func fail(_ message: String, code: Int32 = 1) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(code)
    }

    static func startIfNeeded() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let command = args.first else { return }
        if command == "--help" || command == "-h" { print(usage); exit(0) }
        if args == ["--version"] {
            let info = Bundle.main.infoDictionary
            let version = info?["CFBundleShortVersionString"] as? String ?? "dev"
            let build = info?["CFBundleVersion"] as? String ?? "local"
            print("Silk \(version) (\(build))")
            exit(0)
        }
        guard ["export", "templates", "preview", "check"].contains(command) else {
            return
        }
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        DispatchQueue.global().asyncAfter(deadline: .now() + 120) { fail("导出超时") }
        Task { @MainActor in
            do {
                try await run(args)
                exit(0)
            } catch { fail(error.localizedDescription) }
        }
        application.run()
        exit(1)
    }

    static func run(_ args: [String]) async throws {
        let store = ConfigStore.shared
        store.reload()
        let templates = store.config.templates
        if args == ["templates"] {
            for template in templates { print(template.name) }
            return
        }
        if args == ["templates", "--json"] {
            let rows = templates.map { ["name": $0.name, "layout": $0.layout, "font": $0.font, "decoration": $0.decoration] }
            print(String(decoding: try JSONEncoder().encode(rows), as: UTF8.self))
            return
        }
        let command = args[0]
        guard command != "templates", args.count >= 2 else { fail(usage, code: 2) }
        let stdin = args[1] == "--stdin"
        guard stdin || !args[1].hasPrefix("-") else { fail(usage, code: 2) }
        let input = URL(fileURLWithPath: args[1])
        var output: String?, name: String?, force = false
        var options = args.dropFirst(2).makeIterator()
        while let option = options.next() {
            switch option {
            case "--force":
                guard !force else { fail(usage, code: 2) }
                force = true
            case "-o", "--output":
                guard output == nil, let value = options.next(), !value.isEmpty, !value.hasPrefix("-") else { fail(usage, code: 2) }
                output = value
            case "--template":
                guard name == nil, let value = options.next(), !value.isEmpty, !value.hasPrefix("-") else { fail(usage, code: 2) }
                name = value
            default: fail(usage, code: 2)
            }
        }
        let checking = command == "check"
        guard checking ? (output == nil && !force) : !(output ?? "").isEmpty else { fail(usage, code: 2) }
        let url = URL(fileURLWithPath: output ?? ".")
        let ext = checking ? "" : url.pathExtension.lowercased()
        let formats = command == "preview" ? ["png","jpg","jpeg"] : ["png","jpg","jpeg","html","pdf","docx"]
        let styled = !["html","docx"].contains(ext)
        guard checking || formats.contains(ext), styled || name == nil else { fail(usage, code: 2) }
        let selected = name ?? store.config.imageExport.template
        let template = templates.first { selected.isEmpty || $0.name == selected }
        if styled && template == nil { fail("找不到模板 \(selected)，请运行 silk templates", code: 2) }
        if !checking && FileManager.default.fileExists(atPath: url.path) {
            guard force else { fail("输出已存在，请指定 --force") }
            if !stdin {
                let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey]
                let source = try input.resourceValues(forKeys: keys)
                let target = try url.resourceValues(forKeys: keys)
                guard let id = source.fileResourceIdentifier, let other = target.fileResourceIdentifier,
                      !id.isEqual(other) else { fail("不能覆盖输入文件") }
            }
        }
        let text: String
        if stdin {
            guard let value = String(data: FileHandle.standardInput.readDataToEndOfFile(), encoding: .utf8)
            else { fail("标准输入需要 UTF-8", code: 2) }
            text = value
        } else {
            text = try String(contentsOf: input, encoding: .utf8)
        }
        let base = stdin ? URL.currentDirectory() : input.deletingLastPathComponent()
        let preview = PreviewController()
        defer { withExtendedLifetime(preview) {} }
        while !preview.ready { try await Task.sleep(for: .milliseconds(25)) }
        preview.setDocument(text, base: base)
        let data: Data
        if ext == "docx" {
            let payload = try await withCheckedThrowingContinuation { continuation in
                preview.exportWord { continuation.resume(with: $0) }
            }
            data = try await WordExport.data(for: payload, base: base)
        } else {
            let body = try await withCheckedThrowingContinuation { continuation in
                preview.exportBody { continuation.resume(with: $0) }
            }
            let html = HTMLExport.document(body, fallbackTitle: stdin ? "Untitled" : input.deletingPathExtension().lastPathComponent)
            if ext == "html" {
                data = Data(html.utf8)
            } else if let template {
                if checking {
                    try await check(html, template)
                    return
                }
                if ext == "pdf" {
                    data = try await ImageExport.layoutPDF(html: html, template: template).data
                } else {
                    let image: CGImage
                    if command == "preview" {
                        let page = try await ImageExport.layoutPDF(html: html, template: template, forBitmap: true)
                        image = try await ImageExport.rasterize(page.data, height: page.height, scale: 0.5)
                    } else {
                        image = try await ImageExport.render(html: html, template: template)
                    }
                    data = try await ImageExport.encode(image, format: ext == "png" ? .png : .jpeg)
                }
            } else { fail("缺少模板") }
        }
        try data.write(to: url, options: force ? .atomic : .withoutOverwriting)
        print(url.path)
    }

    static func check(_ html: String, _ template: ImageTemplate) async throws {
        let renderer = PrintRenderer.checkout()
        defer { PrintRenderer.recycle(renderer) }
        let web = renderer.webView
        web.setFrameSize(NSSize(width: ImageExport.width, height: 900))
        let height = try await renderer.load(html, template: template, paginated: false)
        let script = #"""
        (() => {
          const issues = [];
          const tables = [...document.querySelectorAll('table')];
          for (const el of document.querySelectorAll('body,article,section,table,th,td,pre,p,li,h1,h2,h3,h4,h5,h6')) {
            const cell = el.closest('td,th');
            const where = cell ? '表'+(tables.indexOf(cell.closest('table'))+1)+' 行'+(cell.parentElement.rowIndex+1)+' 列'+(cell.cellIndex+1) : el.tagName;
            const rect = el.getBoundingClientRect();
            if (!rect.width) continue;
            if (rect.left < -1 || rect.right > window.innerWidth+1 || el.scrollWidth > el.clientWidth+1)
              issues.push(where+' 横向溢出 '+el.innerText.slice(0,32));
            if (!el.matches('td,th,p,li,h1,h2,h3,h4,h5,h6')) continue;
            const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
            const range = document.createRange();
            while (walker.nextNode()) {
              const node = walker.currentNode;
              if (node.parentElement.closest('td,th,p,li,h1,h2,h3,h4,h5,h6') !== el) continue;
              for (const m of node.data.matchAll(/[+−-]?\d+(?:[.,]\d+)*(?:[ \u00a0]?(?:%|％|万元|元|人|次|秒|万|亿|GB|MB|B))?/g)) {
                range.setStart(node,m.index);
                range.setEnd(node,m.index+m[0].length);
                const boxes = [...range.getClientRects()];
                if (boxes.some(b => b.top >= boxes[0].bottom-1)) issues.push(where+' 数字断行 '+m[0]);
              }
            }
          }
          return issues;
        })()
        """#
        guard var issues = try await web.evaluateJavaScript(script) as? [String] else { fail("排版检查失败") }
        if height > ImageExport.maxBitmapHeight { issues.append("超出单张图片高度限制") }
        print("\(template.name) · \(ImageExport.width) × \(height) · \(issues.count) 项提示")
        for issue in issues { print(issue) }
        if !issues.isEmpty { exit(3) }
    }
}
