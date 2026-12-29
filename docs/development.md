# Silk 开发与构建指南

## 环境与构建

- macOS 27、Swift 6，以及具备 macOS 27 SDK 和 Icon Composer 编译支持的 Xcode（图标构建会调用 `xcrun actool`）。
- 修改预览资源或运行前端测试时，需要 Node.js 和 npm。

以下命令均在仓库根目录执行。仓库已包含 `Resources/Preview/` 预览资源，仅修改 Swift 代码时可直接打包：

```bash
# 默认使用 release 配置；调试构建可追加 debug
scripts/build-app.sh
open build.nosync/Silk.app
```

修改 `web/` 后，先重新生成预览资源，再打包应用：

```bash
npm --prefix web ci
npm --prefix web run build
scripts/build-app.sh
```

前端构建输出到 `Resources/Preview/`，修改预览源码时需一并提交对应资源。原生构建缓存位于 `.build.nosync/`，应用产物位于 `build.nosync/`，两者均已被 Git 忽略。

打包脚本使用本地 ad-hoc 签名，构建号取 Git 提交数。用 Xcode 打开 `Package.swift` 可以调试原生代码。

按钮动效使用 [Kubai Icons](https://icons.kubai.design/) 的单色线框图标，[MIT 许可全文](../Resources/Licenses/KubaiIcons.txt)随应用分发；更新图标素材见 [导出脚本](../scripts/export-toolbar-icons.cjs)。

## 发布与自动更新

自动更新使用 [Sparkle](https://sparkle-project.org)（Swift Package，打包时放进 `Contents/Frameworks/`）。`Resources/Info.plist` 中的 `SUFeedURL` 指向 GitHub Release 最新版附带的 `appcast.xml`，`SUPublicEDKey` 为验签公钥，私钥保存在发版电脑的登录钥匙串中。

发版步骤：

1. 同步修改 `Resources/Info.plist` 和 `Resources/QuickLook/Info.plist` 中的 `CFBundleShortVersionString`，通过测试后提交。构建号取 Git 提交数，须比上一版大。
2. 将更新说明放在 `build.nosync/release/Silk-<版本>.md`，运行 `scripts/release.sh` 生成 ZIP 和带有更新签名的 `appcast.xml`。在产物目录用 `shasum -a 256` 对本次 ZIP 计算摘要，保存到 `SHA256SUMS.txt`。
3. 解压 ZIP，核对主应用和 Quick Look 扩展的版本、签名与实际运行效果。确认更新源中的版本、下载地址和文件大小正确，再推送对应提交和 `v<版本>` 标签。
4. 用 `gh release create --draft --verify-tag` 创建草稿，上传已验证的 ZIP、`appcast.xml` 和 `SHA256SUMS.txt`，用 `--notes-file` 指定更新说明。核对附件摘要后发布为最新正式版，再从上一版检查更新。

`scripts/release.sh --publish` 会重新构建并上传 ZIP 和更新源，不包含校验文件。需要发布已验证的产物时，请沿用上面的草稿流程。

`build.nosync/release/` 保存历次 zip 和 appcast，不要删除。换电脑发版前先导出私钥备份：

```bash
.build.nosync/artifacts/sparkle/Sparkle/bin/generate_keys -x silk-sparkle-private-key
```

## 测试

```bash
swift test --no-parallel --scratch-path .build.nosync
npm --prefix web test
# 打包后，在图形登录会话中验证 CLI 和内置 Skill
scripts/test-cli.sh build.nosync/Silk.app
```

原生测试覆盖编码、保存与冲突、软链接、文件树、双链、草稿与恢复、文件夹搜索、差异对照、HTML / Word / 图片导出、模板加载、TOML 配置、环境变量读取、AI 流式响应及写回撤销等。首次运行前端测试前先执行 `npm --prefix web ci`。

## 调试

在一个终端启动带调试接口的应用：

```bash
SILK_DEBUG=1 SILK_PROFILE=dev build.nosync/Silk.app/Contents/MacOS/Silk
```

在另一个终端导出窗口状态或截图：

```bash
swift scripts/debug.swift action=dump path=/tmp/silk-state.txt
swift scripts/debug.swift action=snapshot path=/tmp/silk-window.png
swift scripts/debug.swift action=export format=png template=专业汇报 path=/tmp/silk-report.png
swift scripts/debug.swift action=export format=pdf template=专业汇报 page=long path=/tmp/silk-long.pdf
swift scripts/debug.swift action=export format=pdf template=专业汇报 page=a4 path=/tmp/silk-a4.pdf
swift scripts/debug.swift action=export format=pdf path=/tmp/silk-standard.pdf
```

调试 AI 改写小窗（只打开小窗，不发送请求）：

```bash
swift scripts/debug.swift action=select text=第二段开头
swift scripts/debug.swift action=aiRewrite instruction=润色一下 glowAt=0.12
swift scripts/debug.swift action=snapshot path=/tmp/silk-ai.png
```

更多调试指令见 [DebugHooks.swift](../Sources/Silk/DebugHooks.swift)。

调试 Quick Look 扩展时需先登记构建目录中的扩展：

```bash
pluginkit -a build.nosync/Silk.app/Contents/PlugIns/SilkQuickLook.appex
qlmanage -r
qlmanage -p fixtures/showcase.md
```

`SILK_PROFILE=dev` 默认使用 `~/.config/silk/profiles/dev/config.toml`，状态与日常使用隔离。

## 技术结构

| 部分 | 实现 |
| --- | --- |
| 语言与界面 | Swift 6、AppKit、NSSplitViewController、NSToolbar |
| 源码编辑器 | NSTextView（TextKit 1），增量语法高亮 |
| Markdown 预览 | 常驻 WKWebView、markdown-it，按块增量更新 DOM |
| 公式与图表 | 内置 KaTeX；Mermaid 按需加载 |
| 配置 | Swift 实现的 TOML 子集解析器，默认配置位于 `Resources/Config/` |
| AI 改写 | URLSession 流式读取 OpenAI / Anthropic SSE 响应，复用差异视图 |
| 文件监听 | FSEvents |
| 导出与打印 | 原生端内联样式与图片；整页 PDF / 长图共用离屏排版，Word 生成原生 OOXML |
| Quick Look | 沙盒 App 扩展（`Sources/SilkQuickLook/`） |
| 自动更新 | Sparkle 2，EdDSA 签名的 appcast，托管在 GitHub Release |
| 应用图标 | Icon Composer 分层图标，见 [品牌资源说明](../Resources/Brand/README.md) |

主要目录：`Sources/Silk/`（原生应用）、`Sources/SilkQuickLook/`（Quick Look 扩展）、`web/src/`（预览源码）、`Resources/`（打包资源）、`Tests/SilkTests/` 与 `web/test/`（测试）、`scripts/`（构建与调试脚本）。
