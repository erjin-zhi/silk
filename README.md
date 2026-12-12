# Silk

> Markdown, smooth as silk.

一款 macOS 原生的 Markdown 查看与编辑器，重在查看，也能随手写。面向「AI 生成了一堆 Markdown，翻起来不方便」的日常：打开文件夹就能浏览，切到对照模式就能修改。

当前版本为 `0.2.1`，处于持续开发中。以下说明对应当前源码；最低系统为 **macOS 27**，打包脚本目前生成 **Apple Silicon（arm64）** 应用。

## 下载与安装

从 [GitHub Releases](https://github.com/erjin-zhi/silk/releases/latest) 下载 `Silk-0.2.1.zip`，解压后将 `Silk.app` 拖入「应用程序」文件夹。后续版本可通过「Silk → 检查更新…」更新。

当前安装包使用 ad-hoc 签名，尚未经过 Apple 公证，首次启动可能被 macOS 安全检查拦截。

## 功能

- **三种模式**：阅读、对照、源码。默认首次使用对照模式，侧栏展开、窗口居中。之后恢复上次的模式与窗口状态，也可以在[配置](#配置)里指定打开模式。
- **对照编辑**：在阅读页或对照模式的预览侧右键选择「编辑」，即可定位到对应源码。已选中的文字会在左侧保持选中。两侧滚动同步。
- **文件夹浏览**：侧栏展示 Markdown 文件及修改时间，快速打开支持按文件路径模糊查找。
- **最近打开**：点工具栏右上角的时钟，或选「文件 → 最近打开」，默认保留最近的 5 个文件夹和 10 个文件，数量可调。名称下方显示所在路径，方便区分同名项目。记录在退出后保留，点「清空记录」可清除历史，已打开的窗口不受影响。
- **文件夹全文搜索**：`⇧⌘F` 在整个文件夹的 Markdown 里搜索文字（不分大小写），列出每处命中所在的行；打开结果会滚到那一行并闪烁提示，对照和源码模式下同时选中命中的文字，之后在源码里按 `⌘G` 可以继续查找。
- **AI 整理与改写**：选中一段或处理全文，叠加写作风格和补充要求，生成后先看差异，再决定是否替换。支持 OpenAI 和 Anthropic 兼容接口，需[自行配置模型](#ai-整理与改写)。
- **导出图片**：在「文件 → 导出 → 图片…」里预览整篇长图，可选雾蓝、专业汇报、新途径·汇报、新途径·卡片、新途径·通知、暖笺、素白，保存为 PNG、JPEG 或直接拷贝。通过「模板库」可拷贝当前模板配置、打开配置文件、重新载入配置。详见[模板预览和配置](Templates/README.md)。
- **导出 PDF / HTML** 可先预览整页或 A4 分页的 PDF，也可保存独立的 HTML 文件，内嵌样式、公式字体和本地图片。导出和打印都使用浅色主题，折叠内容展开，图表全部画好。
- **与磁盘原文比较**：「文件 → 与磁盘版本比较…」左右展示磁盘版本和当前编辑内容的排版效果，支持切换到「源码差异」。外部修改引起冲突时，提示条上也有「比较…」。看完可以直接选择存储自己的修改或载入磁盘版本。
- **Quick Look**：在 Finder 里选中 Markdown 文件按空格，用和阅读模式相同的渲染预览。
- **自动更新**：基于 Sparkle，默认每天在后台检查一次；「Silk → 检查更新…」随时手动检查。「关于 Silk」窗口里显示版本号和上次检查时间，可以关闭自动检查，或选择自动下载并在退出时安装。
- **设为默认打开方式**：「Silk → 设为默认 Markdown 打开方式」把 `.md` 和 `.markdown` 交给 Silk 打开；已是默认时菜单项打勾并置灰。
- **实时刷新**：跟随外部文件修改，尽量保留阅读位置；在文末阅读时，新增内容会继续滚动跟随。
- **草稿与恢复**：无需先选保存位置即可写作，退出后恢复文件夹、所选文件和未存走的草稿。
- **原生操作**：支持深浅色外观、源码查找与替换、打印和缩放。

### Markdown 支持

| 类型 | 支持内容 |
| --- | --- |
| 常用语法 | 标题、列表、引用、链接、图片、表格、任务列表、删除线、自动链接 |
| 扩展语法 | 脚注、`==高亮==`、内嵌 HTML、YAML / TOML 文件头 |
| 数学公式 | `$…$`、`$$…$$`、`\(…\)`、`\[…\]`，使用 KaTeX 渲染 |
| 图表与代码 | Mermaid、代码高亮、代码块复制 |
| 提示块 | GitHub 提示块（如 `> [!NOTE]`）、Obsidian callout |
| 双链 | `[[文档]]`、别名和跨文件标题锚点 |

正文中单次回车会显示为换行，空一行才分段。任务列表目前用于展示，勾选状态需在源码中修改。可以打开 [示例文档](fixtures/showcase.md) 查看渲染效果。

### 导出 PDF

选择「文件 → 导出 → PDF…」（`⇧⌘E`），在预览里滚动查看全文，确认后点「存储…」。保存的就是当前预览的 PDF。切换模板或页面会重新排版，排版过程中仍可切换或取消。

- **标准** 沿用原来的 A4 分页效果。第一次打开时默认选它，「整页」不可选。
- **整页** 选用图片模板后默认使用这种方式。整篇排成宽 720 pt 的一页，外观和同模板的长图一致，正文可以选中、搜索。高度超过 14,400 pt 时会提示并自动切到 A4 分页。
- **A4 分页** 适合打印，四边各留 48 pt。保留模板的字体、颜色和标题样式，去掉卡片外框和阴影。色带、丝带、远山和页首贴纸只出现在第一页，页尾贴纸只在全文末尾出现一次。

图片和 PDF 共用[模板库](Templates/README.md)，分开记住上次成功导出的模板。直接打印（`⌘P`）和导出 HTML 沿用原有样式。

### 图片尺寸与格式

图片按固定宽度排版，保留整篇内容，不受窗口宽度、阅读位置和预览缩放影响。普通文档导出宽 1440 像素，排版高度超过 16384 像素的长文自动调整到宽 720 像素。单图高度上限为 32768 像素，超限会提示改用分页 PDF。文字和表格建议用 PNG，包含大量照片时可选 JPEG。拷贝图片始终使用 PNG。

### 草稿与保存

首次直接启动、没有可恢复的窗口时，会打开一份空白草稿；`⌘N` 可以再建一份。草稿在停止输入约 1 秒后自动保存到 `~/Library/Application Support/Silk/Drafts/`，按 `⌘S` 再选择正式文件位置，并根据内容建议文件名。从文件夹窗口新建的草稿，存储面板默认指向该文件夹。

草稿会直接进入可编辑的模式：如果平时使用阅读模式，临时切到对照模式。关闭有内容的草稿时，可以选择存储、删除或取消；直接退出应用则保留草稿，供下次启动恢复。

普通文件在切换文件、窗口失去焦点、关闭窗口或退出应用时尝试自动保存，也可以按 `⌘S` 手动保存。外部修改与本地未保存内容发生冲突时，会提示选择保留本地修改或载入磁盘版本。

### 常用快捷键

| 操作 | 快捷键 |
| --- | --- |
| 打开配置文件 | `⌘,` |
| 重新载入配置 | `⇧⌘,` |
| 新建草稿 | `⌘N` |
| 打开文件或文件夹 | `⌘O` |
| 快速打开 | `⇧⌘O` |
| 存储 | `⌘S` |
| 阅读 / 对照 / 源码 | `⌃⌘1` / `⌃⌘2` / `⌃⌘3` |
| 显示或隐藏侧栏 | `⌃⌘S` |
| 源码查找 / 查找并替换 | `⌘F` / `⌥⌘F` |
| 在文件夹中搜索 | `⇧⌘F` |
| AI 整理与改写，先选参数 | `⌃⌘A` |
| 整理排版 / 润色 / 精简 / 扩写 / 提炼要点，立即生成 | `⌃⌥1`–`⌃⌥5` |
| 导出 PDF | `⇧⌘E` |
| 导出图片 | `⌥⌘E` |
| 在 Finder 中显示 | `⌥⌘R` |
| 打印 | `⌘P` |
| 整体放大 / 缩小 / 实际大小（编辑区和预览一起） | `⇧⌘=` / `⇧⌘-` / `⇧⌘0` |
| 只调编辑区字号：增大 / 减小 | `⌥⌘=` / `⌥⌘-`（「显示 → 编辑器字号」可恢复配置值，默认为 15 pt） |

### 格式快捷键

沿用 Typora 的习惯，在源码编辑区里生效，也可以从菜单栏「格式」或编辑区的右键菜单里点选。有选区时作用在选区上，没有选区时作用在光标所在行；对已经有这种格式的内容再按一次就去掉。

| 操作 | 快捷键 |
| --- | --- |
| 标题 1–6 / 正文 | `⌘1`–`⌘6` / `⌘0` |
| 提升 / 降低标题级别 | `⌘=` / `⌘-` |
| 粗体 / 斜体 / 下划线 | `⌘B` / `⌘I` / `⌘U` |
| 行内代码 / 删除线 | `` ⌃` `` / `` ⌃⇧` `` |
| 链接 / 图片 | `⌘K` / `⌃⌘I` |
| 引用 | `⌥⌘Q` |
| 有序 / 无序 / 任务列表 | `⌥⌘O` / `⌥⌘U` / `⌥⌘X` |
| 代码块 / 表格 | `⌥⌘C` / `⌥⌘T` |

## 配置

按 `⌘,` 或选「Silk → 打开配置文件」，用文本编辑器修改 `~/.config/silk/config.toml`。首次打开时会生成一份全是注释的示例。文件不存在或为空时使用默认值，只需填写想改的项。「Silk → 查看默认配置」可打开[完整默认配置](Resources/Config/default-config.toml)的只读副本。

如果把环境变量 `XDG_CONFIG_HOME` 设为绝对路径，配置文件在 `$XDG_CONFIG_HOME/silk/config.toml`。开发调试时，`SILK_PROFILE=dev` 会把该目录下的配置切换到 `profiles/dev/config.toml`。

下面的配置让之后打开的文档进入阅读模式，编辑时用 18 pt 字号，只保留最近 3 个文件，网页链接用 Safari 打开。

```toml
mode = "read"
editor-font-size = 18

[recent]
files = 3

[link]
browser = "Safari"
```

保存约 0.3 秒后自动重读，也可按 `⇧⌘,` 手动重读。出现错误时，「Silk → 配置问题…」会列出行号，来自引用文件的问题还会标出文件名。写错的项会被跳过，其他设置照常生效。如果多行字符串没写完，Silk 会保留上次成功载入的整份配置，首次启动时使用默认值。

### 配置项

使用 UTF-8 编码的 TOML。文字加引号，数字和布尔值不加引号，`#` 后可写注释。顶层键写在所有表之前。表内的键另起一行，像上面的 `[recent]` 和 `files` 那样写。暂不支持带点的键、内联表和跨行数组。

| 所在位置 | 键 | 默认值 | 可选值与生效方式 |
| --- | --- | --- | --- |
| 顶层 | `config-file` | 无 | 引用一个文件或一行字符串数组，保存后自动重读 |
| 顶层 | `mode` | `"last"` | `last` 沿用上次的模式，`read` 阅读，`split` 对照，`source` 源码。只影响之后打开的文档 |
| 顶层 | `appearance` | `"system"` | `system` 跟随系统，`light` 浅色，`dark` 深色。立即生效，导出和打印始终用浅色 |
| 顶层 | `zoom` | `1.0` | 整体缩放，可选 0.75、0.85、0.92、1、1.1、1.2、1.35、1.5、1.75、2，其他数值取最近一档 |
| 顶层 | `editor-font-size` | `15` | 编辑区字号，11–28 的整数 |
| 顶层 | `editor-font` | `""` | 已安装的字体名，如 `"JetBrains Mono"`。留空或找不到时用系统等宽字体 |
| `[recent]` | `folders` / `files` | `5` / `10` | 文件夹和文件各保留 0–30 条。减少数量会立即截去超出部分，0 清空该组 |
| `[link]` | `markdown` | `"silk"` | 本地 Markdown 链接用 `silk` 在当前应用打开，或用 `system` 交给默认应用 |
| `[link]` | `file` | `"system"` | 其他本地文件用 `system` 交给默认应用，或用 `finder` 在 Finder 中显示 |
| `[link]` | `browser` | `""` | 网页链接可指定浏览器名称或 bundle ID，如 `"Google Chrome"` 或 `"com.apple.Safari"`。留空或找不到时用系统默认浏览器 |
| `[image-export]` | `template` | `""` | 默认模板名，留空沿用上次选择，找不到时用第一项 |
| `[image-export]` | `format` | `"png"` | `png` 或 `jpeg` |
| `[image-export]` | `builtin-templates` | `true` | 设为 `false` 时，图片和 PDF 都只使用自定义模板，PDF 仍可选「标准」 |
| `[pdf-export]` | `template` | `""` | 留空沿用上次导出 PDF 的模板，`"标准"` 表示不套模板。指定的模板不存在或已隐藏时提示配置问题并回到「标准」 |
| `[pdf-export]` | `page` | `"long"` | `long` 整页，`a4` A4 分页。「标准」始终分页 |
| `[[image-template]]` | `name`、`enabled`、排版、颜色和贴纸 | 内置 7 款 | 每个模板单独写一段，详见[模板字段表与预览](Templates/README.md) |

字体、字号和缩放立即应用到所有窗口。快捷键调过的字号和缩放在重启后仍然有效，直到你修改配置中的对应值。「编辑器字号 → 恢复默认」回到配置值，「实际大小」始终回到 1 倍。指定了固定模式后，临时切换模式不会改变下次打开文档的选择。草稿仍会进入可编辑模式。

链接设置在下次点链接时生效，图片和 PDF 的默认设置在下次打开对应表单时生效。要在当前表单查看模板修改，可点「模板库 → 重新载入配置」。最近打开的具体记录、窗口和会话状态等由应用另行保存。自动更新仍在「关于 Silk」里设置。暂不支持用 `[keybind]` 修改通用菜单快捷键。

### 修改图片和 PDF 共用的模板

要让 PDF 默认按「新途径·汇报」分页，在配置里加入下面一段。

```toml
[pdf-export]
template = "新途径·汇报"
page = "a4"
```

在图片或 PDF 导出表单中选好模板，点「模板库 → 拷贝当前模板配置」，把拷贝的段落粘到配置末尾，改名就能新增一款。只想调整某个内置模板时，写同名段落和要改的字段即可。下面的配置会更改「专业汇报」的强调色，并隐藏「暖笺」。

```toml
[[image-template]]
name = "专业汇报"
accent-color = "#15675C"

[[image-template]]
name = "暖笺"
enabled = false
```

内置项保留原顺序，同名项逐字段覆盖，没写的字段沿用内置值。新名字按出现顺序排在最后。用户配置中重名时保留第一项并提示，合并后校验不通过的项不显示。

| `[[image-template]]` 字段 | 可选值或含义 |
| --- | --- |
| `name`、`enabled` | 名称必填，`enabled` 默认 `true`，设为 `false` 可隐藏 |
| `layout`、`decoration` | 布局选 `plain`、`card` 或 `report`，装饰选 `none`、`mist`、`hills` 或 `band` |
| `font`、`font-size`、`line-height`、`padding` | 字体选 `sans` 或 `serif`，正文字号 14–24 px，行高 1.4–2.2 倍，左右内边距 24–80 px |
| `sticker`、`header-sticker` | 页尾、页首的 PNG 贴纸路径，每张最大 16 MiB，空字符串可移除内置贴纸 |
| `text-color`、`secondary-color`、`heading-color`、`accent-color`、`link-color` | 正文、次要文字、标题、强调色、链接。所有颜色都写成 `"#RRGGBB"` |
| `line-color`、`fill-color`、`highlight-color`、`paper-color` | 分隔线、底纹、高亮和纸面颜色 |
| `frame-start-color`、`frame-middle-color`、`frame-end-color` | 卡片渐变的起始、中间和结束颜色 |

### 拆分文件与 API Key

用顶层的 `config-file` 就能把模板、写作方向与风格、模型与 Key 分开存放。下面四个文件放在同一目录。`?` 表示文件可以不存在，`secrets.toml` 在这个例子里是必需的。

```toml
# ~/.config/silk/config.toml
config-file = ["?templates.toml", "?ai.toml", "secrets.toml"]
mode = "split"
```

```toml
# ~/.config/silk/templates.toml
[[image-template]]
name = "部门周报"
layout = "report"
accent-color = "#15675C"
sticker = "logo.png"  # 放在 templates.toml 旁边，没有贴纸就删掉这一行

[[image-template]]
name = "新途径·汇报"
accent-color = "#15675C"  # 只覆盖这款内置模板的强调色
```

```toml
# ~/.config/silk/ai.toml
[[ai.action]]
name = "周报摘要"
prompt = "按项目列出本周结论和待办，保留关键数字。"

[[ai.style]]
name = "团队简报"
prompt = "先给结论，每个项目单独一段，用短句说明进展。"
```

```toml
# ~/.config/silk/secrets.toml
[[ai.provider]]
name = "DeepSeek"
protocol = "openai"
base-url = "https://api.deepseek.com/v1"
model = "deepseek-chat"
api-key = "env:DEEPSEEK_API_KEY"
```

文件名可以自定，每份文件都能写任意配置段。只支持具体文件路径，不会读取整个文件夹或展开 `templates/*.toml`。如果把引用改成 `"?templates/weekly.toml"`，其中的 `sticker = "logo.png"` 就会从 `templates/weekly.toml` 旁边加载 `templates/logo.png`。

只引用一个文件时也可写 `config-file = "templates.toml"`。路径可用绝对路径或 `~/` 开头的路径。相对路径从写下引用的文件所在目录算起，贴纸路径也一样。开头的 `?` 表示文件不存在时不提示。

主文件优先，其余按数组顺序读取。一个文件自己的引用会先读完，再继续读下一项。最多向下引用 3 层，循环引用会被跳过并提示。跨文件的同一设置只取第一次出现的值，同名模板沿用上面的合并规则。主文件和引用文件保存后都会触发重读。

需要分享配置时，将包含 API Key 的整段模型配置放到单独的私人文件，别把它一起分享或提交到 Git。Silk 读取配置时会将权限过宽的主文件和引用文件收紧为 `600`，只在 Silk 配置目录内将相应目录收紧为 `700`，不改外部引用所在目录的权限。

模型的 Key 也可写成 `api-key = "env:DEEPSEEK_API_KEY"`。变量名用英文字母或下划线开头，后面可加数字，不写 `$`。从程序坞或 Finder 启动时，应用通常拿不到 `~/.zshrc` 里 `export` 的变量。Silk 在发请求前先查进程环境，找不到时再用登录 shell 查询，最多等 5 秒。查询成功后会缓存，修改变量后按 `⇧⌘,` 清除缓存。

### AI 整理与改写

Silk 不预设模型和账号。按 `⌘,` 打开配置文件，添加一段 `[[ai.provider]]`。下面的示例使用环境变量 `DEEPSEEK_API_KEY`，还添加了一个「会议纪要」方向和一个「项目周报」风格。请把服务地址、模型名和 Key 换成自己能用的值。如果已有 `[ai]`，将设置写进原来的表即可。

```toml
[ai]
default-provider = "DeepSeek"
builtin-actions = true
builtin-styles = true

[[ai.provider]]
name = "DeepSeek"
protocol = "openai"
base-url = "https://api.deepseek.com/v1"
api-key = "env:DEEPSEEK_API_KEY"
model = "deepseek-chat"
max-tokens = 16000
timeout = 180

[[ai.action]]
name = "会议纪要"
hint = "分清已决定的事项和还要讨论的问题"
keybind = "ctrl+opt+9"
prompt = """
按议题整理会议纪要，分别列出结论、待办和未决问题。
只在原文明确提到时写出负责人和截止时间。
"""

[[ai.style]]
name = "项目周报"
hint = "先说进度，再列风险"
prompt = "每个项目用一个小标题，首句概括进度。风险和待协调事项分行列出。"
```

保存配置后，已打开的表单会刷新模型列表。查看「Silk → 查看默认配置」末尾的注释，可找到 Claude、通义千问、Ollama、LM Studio 等服务的示例。

**在阅读页改写。** 在阅读页或对照模式的预览侧选中文字，右键选择「AI 改写 → 整理与改写…」。表单默认处理选区，也可以切换到全文。没有选区时默认处理全文。遇到跨越复杂格式、无法准确对应源码的选区，Silk 会提示重新选择，不会发送内容。

**先选参数再生成。** 在编辑器里选中一段，按 `⌃⌘A` 打开「AI → 整理与改写…」。阅读模式下直接按这个快捷键会处理全文。选择方向和风格，按需添加补充要求。再点一次已选方向可取消选择，只按补充要求改写。核对「将发送到」显示的主机名后点「开始」。

**直接生成。** 点「AI」菜单里的方向、编辑器或预览右键菜单里的「AI 改写」方向，或按该方向的快捷键，都会立刻按当前范围发送请求。表单会沿用上次选择的风格和模型。

每次请求只发送本次编辑要求和对应范围的内容，不附带历史对话。处理全文时，开头的 YAML 或 TOML 文件头留在本机，生成后原样拼回。处理选区时会发送选中的全部文字，包括选中的文件头。

生成时可点「停止」，或按 Esc 取消并关闭表单。生成后默认显示「排版对比」，左边是改写前，右边是改写后。两侧按段落对齐，红绿底色标出变化，右上角的箭头可以逐处跳转。选区改写也会放回全文预览，上下文只用于本机排版。对比页支持本地图片，不加载远程图片。切换到「结果」可单独看改写后的全文，用「源码差异」核对链接地址等细节。

可以拷贝结果、调整参数后重新生成，或点「替换」写回，写回后按一次 `⌘Z` 即可撤销。正文超过 60,000 字符时会提示分段处理。输出被截断或原文已变化时，仍可拷贝结果，不能直接替换。

#### AI 配置项

| 所在位置 | 键 | 用法 |
| --- | --- | --- |
| `[ai]` | `default-provider` | 填模型的 `name`，留空或找不到时选第一个。上次用过的模型仍可用时优先沿用 |
| `[ai]` | `builtin-actions` / `builtin-styles` | 默认均为 `true`。设为 `false` 可分别关闭内置方向或内置风格 |
| `[[ai.provider]]` | `name` / `model` | 必填。前者是表单里的唯一名称，后者是发给服务商的模型名或接入点 ID |
| `[[ai.provider]]` | `protocol` | 必填。`openai` 使用 Chat Completions，`anthropic` 使用 Messages。服务需支持流式输出 |
| `[[ai.provider]]` | `base-url` | 必填。使用 HTTPS，仅 `localhost`、`127.0.0.1`、`::1` 允许 HTTP。Silk 会按协议补齐 `/chat/completions` 或 `/v1/messages` |
| `[[ai.provider]]` | `api-key` | 直接填写 Key 或使用 `env:变量名`，本机模型不需要时可省略 |
| `[[ai.provider]]` | `max-tokens` | 输出上限，256–200000 的整数，默认 16000 |
| `[[ai.provider]]` | `timeout` | 超时秒数，10–1800 的整数，默认 180 |
| `[[ai.provider]]` | `temperature` | 0–2，省略时不发送。`anthropic` 协议下会提示并忽略 |
| `[[ai.action]]` / `[[ai.style]]` | `name` / `prompt` | 新增方向或风格时必填，名称在同类中唯一，提示词最多 64 KiB |
| `[[ai.action]]` / `[[ai.style]]` | `hint` / `enabled` | 鼠标悬停说明可省略。`enabled` 默认为 `true`，设为 `false` 时隐藏 |
| `[[ai.action]]` | `keybind` | 可选，保存后立即更新菜单快捷键 |

内置方向有整理排版、润色、精简、扩写、提炼要点，内置风格有公众号、小红书、正式汇报、口语化。两者沿用[图片模板的合并规则](#修改图片模板)，可按名称只改一个字段。模型没有内置项，重名时保留第一项。常用的补充要求可在表单里点「存为方向…」，填写新名字后会在主配置文件末尾追加一段 `[[ai.action]]`，保留原有内容。

方向快捷键用 `+` 连接，至少包含 `cmd`、`ctrl`、`opt`（或 `alt`）中的一个，还可加 `shift`。最后写单个英文字母、数字、`f1`–`f12`，或 `comma`、`period`、`equal`、`minus`、`slash`。与菜单项或排在前面的方向冲突时，Silk 会提示被谁占用，仍可在菜单中点选方向。

## 开发

### 环境与构建

- macOS 27、Swift 6，以及具备 macOS 27 SDK 和 Icon Composer 编译支持的 Xcode。图标构建会调用 `xcrun actool`。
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

前端构建输出到 `Resources/Preview/`，修改预览源码时需一并提交对应资源。原生构建缓存位于 `.build.nosync/`，应用产物位于 `build.nosync/`，两者均已被 Git 忽略。依赖默认安装到 `web/node_modules/`；如需使用 `.nosync` 目录和软链接，需要自行配置。

打包脚本使用本地 ad-hoc 签名，构建号取 Git 提交数。用 Xcode 打开 `Package.swift` 可以调试原生代码。

### 发布与自动更新

自动更新使用 [Sparkle](https://sparkle-project.org)（Swift Package，打包时放进 `Contents/Frameworks/`）。`Resources/Info.plist` 里的 `SUFeedURL` 指向 GitHub Release 最新版附带的 `appcast.xml`，`SUPublicEDKey` 是更新包验签用的公钥；对应的私钥保存在发版电脑的登录钥匙串里。

发版步骤：

1. 修改 `Resources/Info.plist` 的 `CFBundleShortVersionString` 并提交。构建号取提交数，须比上一版大。
2. 可选：在 `build.nosync/release/` 放一份 `Silk-<版本>.md`，作为更新窗口里的更新说明。
3. 运行 `scripts/release.sh` 生成签名后的 zip 和 `appcast.xml`；确认无误后运行 `scripts/release.sh --publish`，用 `gh` 创建 `v<版本>` Release 并上传两个文件。

`build.nosync/release/` 保存历次的 zip 和 appcast，`generate_appcast` 每次只追加新版本，不要删除。换电脑发版前，先导出私钥备份：

```bash
.build.nosync/artifacts/sparkle/Sparkle/bin/generate_keys -x silk-sparkle-private-key
```

私钥丢失后，已安装的 Silk 无法再验证新版本，也就收不到更新。应用目前只用 ad-hoc 签名，Sparkle 靠 EdDSA 签名确认更新包来源；首次从网上下载安装时仍需在 Finder 里右键打开。

### 测试

```bash
swift test --scratch-path .build.nosync
npm --prefix web test
```

原生测试覆盖编码、保存与冲突、软链接、文件树、双链、草稿与启动恢复、文件夹搜索、差异对照、HTML 和图片导出、模板加载、TOML 解析、配置合并与自动重载、环境变量读取、AI 请求和流式响应、写回与撤销，以及编辑器排版和外观。AI 网络测试用自定义 `URLProtocol` 模拟服务，无需真实 API Key。预览测试覆盖增量解析与整篇解析的一致性、标题锚点和换行行为。首次运行前端测试前，先执行 `npm --prefix web ci`。

### 调试

在一个终端启动带调试接口的应用：

```bash
SILK_DEBUG=1 SILK_PROFILE=dev build.nosync/Silk.app/Contents/MacOS/Silk
```

再从另一个终端导出窗口状态或截图：

```bash
swift scripts/debug.swift action=dump path=/tmp/silk-state.txt
swift scripts/debug.swift action=snapshot path=/tmp/silk-window.png
swift scripts/debug.swift action=export format=png template=专业汇报 path=/tmp/silk-report.png
swift scripts/debug.swift action=export format=pdf template=专业汇报 page=long path=/tmp/silk-long.pdf
swift scripts/debug.swift action=export format=pdf template=专业汇报 page=a4 path=/tmp/silk-a4.pdf
swift scripts/debug.swift action=export format=pdf path=/tmp/silk-standard.pdf
```

打开一篇有正文的文档后，可用下面的命令预选 AI 方向和风格。调试指令只打开表单，不发送请求。

```bash
swift scripts/debug.swift action=aiRewrite direction=润色 style=公众号
swift scripts/debug.swift action=windowSnapshot which=sheet path=/tmp/silk-ai.png
```

调试接口还支持 `action=search query=…`（可加 `pick=N` 直接打开第 N 处结果）、`action=export format=pdf|html|png|jpeg path=…`（图片可加 `template=模板名`，默认 `雾蓝`）、`action=compare`、`action=about`、`action=checkForUpdates`（可加 `background=1 autoDownload=1` 在后台下载、退出时安装），以及用 `action=windowSnapshot which=sheet|panel|about|front path=…` 截取表单、浮动面板、关于窗口或 Sparkle 的更新窗口等最前面的其他窗口。

Quick Look 扩展随应用一起打包在 `Contents/PlugIns/`。在构建目录里调试时，需要先登记扩展；若同时装了其他提供 Markdown 预览的 App（如 MarkEdit），系统可能优先用它们的扩展，可在「系统设置 → 通用 → 登录项与扩展 → Quick Look」里调整：

```bash
pluginkit -a build.nosync/Silk.app/Contents/PlugIns/SilkQuickLook.appex
qlmanage -r
qlmanage -p fixtures/showcase.md
```

扩展运行在沙盒里，读不到外面应用包里的文件，所以打包脚本会把预览资源复制一份到扩展里（不含体积较大的 Mermaid；读不到时图表显示为源码）。文档旁边的本地图片在 Quick Look 中也可能因沙盒限制而不显示。

上述 `SILK_PROFILE=dev` 默认使用 `~/.config/silk/profiles/dev/config.toml`，窗口恢复记录、最近打开记录、草稿、视图模式、缩放和编辑器字号也与日常使用分开。调试截图无需录屏权限，更多操作见 [DebugHooks.swift](Sources/Silk/DebugHooks.swift)。

### 技术结构

| 部分 | 实现 |
| --- | --- |
| 语言与界面 | Swift 6、AppKit、NSSplitViewController、NSToolbar |
| 源码编辑器 | NSTextView（TextKit 1），增量语法高亮 |
| Markdown 预览 | 常驻 WKWebView、markdown-it，按块增量更新 DOM |
| 公式与图表 | 内置 KaTeX；Mermaid 脚本按需加载 |
| 配置 | Swift 实现的 TOML 子集解析器，内置参考配置和贴纸在 `Resources/Config/` |
| AI 整理与改写 | URLSession 流式读取 OpenAI 和 Anthropic 兼容接口的 SSE 响应，复用差异视图 |
| 文件监听 | FSEvents |
| 导出与打印 | 预览页交出整篇 HTML，原生端内联样式、字体和图片。整页 PDF 和长图共用离屏排版，图片再转成位图。A4 PDF 通过 WebKit 分页，PDFKit 预览和存储使用同一份数据 |
| Quick Look | 沙盒 App 扩展（`Sources/SilkQuickLook/`），加载同一套预览页 |
| 自动更新 | Sparkle 2，EdDSA 签名的 appcast，托管在 GitHub Release |
| 应用图标 | Icon Composer 分层图标，见 [品牌资源说明](Resources/Brand/README.md) |

主要目录：`Sources/Silk/` 为原生应用，`Sources/SilkQuickLook/` 为 Quick Look 扩展，`web/src/` 为预览源码，`Resources/` 为打包资源，`Tests/SilkTests/` 和 `web/test/` 为测试，`scripts/` 为构建及调试脚本。

## 性能

优化目标：安装包小于 10 MB、冷启动小于 0.3 秒、流畅打开 5 MB 文档、打字到预览更新控制在 16 ms 内。这些是目标，尚不代表全部达成。

以下为初版 README 留存的本地测量记录（M 系列 Mac、release 构建），缺少完整基准环境记录，仅供参考，未随本次文档整理重新测量：

| 场景 | 耗时 |
| --- | --- |
| 冷启动到窗口出现 | 约 0.6 秒（进程启动起算） |
| 普通文档打字到预览更新 | 1–3 ms |
| 75 万字文档：打开 | 约 0.2 秒 |
| 75 万字文档：每次打字（原生编辑器 / 预览） | 约 9 ms / 3 ms |

预览优先重新解析改动附近的块，离视口较远的块使用等高占位，以减少大文档的解析和渲染开销。

## 后续计划

- 文件夹搜索支持正则和替换。
- 导出时可选深色主题和纸张样式。

## 项目记录

- 归属：个人项目。
- 名称：原名 Lightmark，因与已有同类 App 重名，2026-11-01 改为 Silk。
