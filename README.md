# Silk

> Markdown, smooth as silk.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/readme-hero-dark.png">
  <img src="docs/images/readme-hero-light.png" alt="Silk：一条流动的丝绸" width="100%">
</picture>

一款 macOS 原生的 Markdown 查看与编辑器，重在查看，也能随手写。面向「AI 生成了一堆 Markdown，翻起来不方便」的日常：打开文件夹就能流畅浏览，切到对照模式即可修改。

**macOS 27+ · Apple Silicon · 原生 Swift / AppKit · Sparkle 应用内更新**

## 快捷安装

推荐使用 [Homebrew](https://github.com/erjin-zhi/homebrew-tap) 一键安装（会自动解除首次打开的系统隔离拦截）：

```bash
brew tap erjin-zhi/tap
brew trust erjin-zhi/tap # Homebrew 7+ 首次需要
brew install --cask silk
```

也可以前往 [GitHub Releases](https://github.com/erjin-zhi/silk/releases/latest) 手动下载压缩包，解压后将 `Silk.app` 拖入「应用程序」。安装后支持在「Silk → 检查更新…」自动更新。

## 功能亮点

- **三种视图与对照编辑**：支持阅读、对照、源码三种模式。单文件默认干净阅读，文件夹支持双栏同步滚动；预览区右键「编辑」可直接定位对应源码。
- **文件夹浏览与全文搜索**：侧栏集中管理已打开标签、文件夹树与最近记录；支持 `⇧⌘O` 模糊快速打开与 `⇧⌘F` 跨文件夹全文搜索定位。
- **完整的 Markdown 渲染**：原生支持表格、任务列表、脚注、`==高亮==`、YAML / TOML 文件头、KaTeX 数学公式、Mermaid 图表、代码高亮与复制、GitHub / Obsidian 提示块以及 `[[双链]]`（可打开 [示例文档](fixtures/showcase.md) 预览）。
- **Finder Quick Look 预览**：在 Finder 中选中 Markdown 文件按空格，即可使用与 Silk 一致的渲染效果快速预览；也支持一键设为 `.md` 默认打开方式。
- **选区 AI 改写**：选中段落（或全文）按 `⌃⌘A` 呼出改写小窗，直接输入要求即可流式生成，先看红绿 Diff 对比再一键替换或撤销。支持 OpenAI / Anthropic 兼容接口与本地模型。
- **多格式精美导出**：内置 7 款排版模板，支持导出长图（PNG / JPEG）、整页或 A4 分页 PDF、保留原生样式与公式图表的 Word（`.docx`）以及独立 HTML。
- **草稿、编辑历史与文件对比**：支持不选路径直接开写草稿并自动恢复；自动保存最近 30 个历史版本随时回溯；外部修改自动实时刷新，发生冲突时支持可视化比对。

![对照模式](docs/images/readme-split.png)

*对照模式：左侧源码编辑，右侧实时渲染，滚动同步。*

![AI 改写小窗](docs/images/readme-ai.png)

*AI 改写：支持按选区或全文改写，直观查看差异后决定是否替换。*

![雾蓝、暖笺、素白三款模板](docs/images/readme-templates.png)

*长图与 PDF 共用内置模板库，全部模板与自定义方式见[模板库](Templates/README.md)。*

## 性能

原生 Swift / AppKit 架构配合局部增量解析与视口外等高占位，确保超大文档下依然跟手流畅。

本地测量参考（M 系列 Mac，release 构建）：

| 场景 | 耗时 |
| --- | --- |
| 冷启动到窗口出现 | 约 0.6 秒（进程启动起算） |
| 普通文档打字到预览更新 | 1–3 ms |
| 75 万字文档：打开 | 约 0.2 秒 |
| 75 万字文档：每次打字（原生编辑器 / 预览） | 约 9 ms / 3 ms |

<sub>注：以上为初版留存的本地测量记录，仅供参考。</sub>

## 常用快捷键

<details>
<summary>展开查看常用与格式快捷键</summary>

| 操作 | 快捷键 |
| --- | --- |
| 新建草稿 / 打开 / 快速打开 | `⌘N` / `⌘O` / `⇧⌘O` |
| 阅读 / 对照 / 源码模式 | `⌃⌘1` / `⌃⌘2` / `⌃⌘3` |
| 显示或隐藏侧栏 | `⌃⌘S` |
| 查找 / 替换 / 文件夹全文搜索 | `⌘F` / `⌥⌘F` / `⇧⌘F` |
| AI 改写 / 快捷指令（排版、润色、精简、扩写、提炼） | `⌃⌘A` / `⌃⌥1`–`⌃⌥5` |
| 导出 PDF / 图片 / Word | `⇧⌘E` / `⌥⌘E` / `⌃⌥⌘E` |
| 整体缩放 / 调整编辑器字号 | `⇧⌘=` `⇧⌘-` `⇧⌘0` / `⌥⌘=` `⌥⌘-` |
| 打开配置 / 重新载入配置 | `⌘,` / `⇧⌘,` |

格式快捷键沿用 Typora 习惯：`⌘1`–`⌘6`（标题）、`⌘B` / `⌘I` / `⌘U`（粗体/斜体/下划线）、`⌘K`（链接）、`⌥⌘O` / `⌥⌘U` / `⌥⌘X`（列表）、`⌥⌘C` / `⌥⌘T`（代码块/表格）。

</details>

## 更多文档

- **个性化配置（外观、字体、自定义模板、AI 模型接入）**：按 `⌘,` 打开 `~/.config/silk/config.toml`，完整字段说明见 [配置指南](docs/configuration.md) 与 [模板库](Templates/README.md)。
- **源码构建、调试与发版**：见 [开发与构建指南](docs/development.md)。
