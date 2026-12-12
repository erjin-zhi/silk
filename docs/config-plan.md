# Silk 统一配置文件：实施方案

> 交给 Codex 开发，完成后由 Claude 验收。先做本方案，再做 [AI 整理与改写](ai-assist-plan.md)，后者依赖这里的配置系统。本文没写到的细节，沿用仓库现有写法。

## 1. 思路

参照 Ghostty：**所有用户设置放在一个纯文本文件里**，用文本编辑器改，保存即生效，没有设置窗口。

- 路径：`~/.config/silk/config.toml`（与 Ghostty 的 `~/.config/ghostty/config` 同一习惯）。进程环境里有 `XDG_CONFIG_HOME` 时用 `$XDG_CONFIG_HOME/silk/config.toml`。
- 文件可以不存在，也可以是空的，这时全部用默认值。用户只写想改的项。
- 默认只有这一个文件。想把 API Key 或很长的风格拆出去的人，可以用 `config-file` 引用别的文件（第 3.4 节），不想拆的人感觉不到这个机制。
- 应用**从不重写**这个文件，只在两种情况下动它：首次「打开配置文件」时文件不存在，写一份全是注释的骨架；AI 表单里「存为方向」时在文件**末尾追加**一段（见 AI 方案）。
- 默认值、内置图片模板、内置 AI 方向和风格都写在随应用分发的 `default-config.toml` 里。这份文件既是代码读取的默认配置，也是给用户看的参考文档（菜单「查看默认配置」打开它）。

### 1.1 为什么用 TOML，而不是 Ghostty 自己的 `key = value`

Ghostty 的配置项都是单个值。Silk 要写多组同类结构（多个模型、多个模板、多个方向），AI 方向还要写多行提示词。Ghostty 那种格式写不清楚这些。TOML 的观感和 Ghostty 接近（一行一项、`#` 注释、不用嵌套括号），还能写 `[[ai.provider]]` 这样的分组和 `"""` 多行文字，编辑器也都有语法高亮。

### 1.2 配置和状态分开

配置文件只放用户**主动决定**的事。应用自己记住的东西仍然存在 `UserDefaults`，不进配置文件：

| 留在 `UserDefaults`（状态） | 进配置文件（设置） |
| --- | --- |
| 最近打开的记录、窗口和侧栏位置、上次的会话（文件夹、文件、草稿） | 打开文档用什么模式、外观、字号、缩放 |
| 上次用的模式（`mode = "last"` 时用）、用快捷键临时调过的字号和缩放（规则见 3.2） | 最近打开保留几条 |
| 导出图片时上次选的模板和格式、AI 表单上次选的方向 / 风格 / 模型 | 链接怎么打开 |
| Sparkle 自动更新的开关（「关于 Silk」窗口里已有开关，保持不动） | 图片模板、AI 模型 / 方向 / 风格（含方向的快捷键） |

## 2. 文件格式（TOML 子集）

自己写解析器（`ConfigParser.swift`），不引入依赖。原则：**Silk 接受的写法一定是合法 TOML，意思也和 TOML 一致**；合法 TOML 但 Silk 不支持的写法，报「暂不支持这种写法」。

支持：

- UTF-8（允许 BOM），LF 或 CRLF。
- `#` 注释（字符串外）、空行。
- 键：裸键 `[A-Za-z0-9_-]+`。不支持带点的键（`a.b = 1`）和带引号的键。
- 表头：`[name]`、`[a.b]`、`[[name]]`、`[[a.b]]`，各段都是裸键。`[[a.b]]` 往表 `a` 的数组 `b` 里追加一项。
- 值：基本字符串 `"…"`（转义 `\" \\ \n \t \r \uXXXX`）、字面字符串 `'…'`、多行 `"""…"""` 和 `'''…'''`（紧跟开头引号的换行去掉）、整数、小数、`true` / `false`。
- **字符串数组**：只支持写在一行里的 `["a", 'b']`（允许末尾逗号），目前只给 `config-file` 用。
- 不支持：其他类型的数组、跨行数组、内联表、日期时间、`[[a]]` 下面再开 `[a.sub]` 子表。

**出错时尽量像 Ghostty 一样逐行跳过**：

| 错误 | 处理 |
| --- | --- |
| 某一行写错（没有 `=`、值没加引号如 `mode = split`、不支持的写法） | 跳过这一行，记一个问题，其余照常 |
| 表头写错 | 跳过这个表头，直到下一个正确表头之前的行都忽略，记一个问题 |
| 同一个表里键重复、同名 `[表]` 出现两次 | 保留第一个，记一个问题 |
| 多行字符串没闭合 | **整个文件作废**：启动时用默认值；运行中重新载入时保留上一次成功载入的配置。这样编辑器写到一半自动保存时，不会把设置全部打回默认 |

问题提示要对普通人友好，带行号，例如：

- `第 3 行：文字要加引号，例如 mode = "split"`
- `第 12 行：mode 只能是 last、read、split、source`
- `第 20 行：未知配置项 editor-fontsize`（帮用户发现拼写错误）

解析结果保留每个值的行号，供第 3 层校验报错用。

## 3. 配置项

下面就是 `default-config.toml` 的主体（注释即文档）。模板、方向、风格的完整内置内容见第 4、5 节。

```toml
# ───── 引用其他配置文件（第 3.4 节）─────
# config-file = ["secrets.toml", "?styles.toml"]

# ───── 显示 ─────
mode = "last"              # 打开文档时的模式：last 沿用上次 / read 阅读 / split 对照 / source 源码
appearance = "system"      # 外观：system 跟随系统 / light 浅色 / dark 深色。导出和打印始终用浅色
zoom = 1.0                 # 整体缩放，取 0.75 0.85 0.92 1 1.1 1.2 1.35 1.5 1.75 2 之一
editor-font-size = 15      # 编辑区字号，11–28
editor-font = ""           # 编辑区字体名，例如 "JetBrains Mono"；空 = 系统等宽字体

# ───── 最近打开 ─────
[recent]
folders = 5                # 保留几个文件夹，0–30，0 = 不显示
files = 10                 # 保留几个文件，0–30

# ───── 链接 ─────
[link]
markdown = "silk"          # 指向 Markdown 文件的链接：silk 在 Silk 里打开 / system 交给默认应用
file = "system"            # 指向其他本地文件：system 用默认应用打开 / finder 在 Finder 中显示
browser = ""               # 网页链接用哪个浏览器：应用名（"Google Chrome"）或 bundle id；空 = 系统默认

# ───── 导出图片 ─────
[image-export]
template = ""              # 默认模板名；空 = 上次用的
format = "png"             # png / jpeg
builtin-templates = true   # false = 不要内置模板，只用下面自己写的
```

这一版**不做** `[keybind]`（见第 6 节）；用户写了 `[keybind]` 时记一条问题「[keybind] 将在之后的版本支持，目前已忽略」，不当成未知表报错。

### 3.1 校验

- 枚举值不在列表里、数字超出范围、类型不对：这一项用默认值，记问题。
- `zoom` 不在档位里时取最近的一档，记问题。
- `editor-font` 找不到字体：用系统等宽字体，记问题。粗体、斜体用 `NSFontManager` 转换，转不了就用原字体。
- `browser`：在 `NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!)` 的结果里按 bundle id 或显示名（不区分大小写，可省略 `.app`）匹配；找不到就用系统默认，记问题。

### 3.2 字号和缩放：配置值与快捷键的关系

配置里写的是**默认值**；`⇧⌘=`、`⌥⌘=` 这些快捷键照旧可用，调过的值照旧记住。规则（纯函数，必须测试）：

- `UserDefaults` 同时记「调过的值」和「调的时候配置里的值」。
- 启动或重新载入时：配置里的值和记下的「当时配置值」**不同**，说明用户改了配置文件，以配置为准并清掉调过的值；**相同**就用调过的值。
- 「编辑器字号 → 恢复默认」回到配置里的 `editor-font-size`；「实际大小」仍然是 1 倍。

`mode` 同理：`mode = "last"` 时保持现在的行为（记住上次的模式）；写了具体模式时，每次打开文档都用它，会话中切换照常但不记住。草稿临时切到可编辑模式的逻辑不变。

### 3.3 生效时机

| 配置 | 何时生效 |
| --- | --- |
| `appearance` | 立即（`NSApp.appearance`） |
| `zoom`、`editor-font-size`、`editor-font` | 立即应用到所有窗口（按 3.2 规则） |
| `mode` | 之后打开的文档；当前文档不强行切换 |
| `recent` | 立即，列表超出的部分截掉 |
| `link` | 下一次点链接 |
| 图片模板 | 下一次打开导出图片表单 |
| AI 方向的快捷键 | 立即重建「AI」菜单 |
| AI 模型 / 方向 / 风格 | 下一次打开 AI 菜单或表单 |
| `config-file` | 立即；新引用的文件也开始被监视 |

### 3.4 引用其他配置文件 `config-file`

让主配置可以拆出去一部分，典型用法：

```toml
# -Ly5jb25maWcvc2lsay9jb25maWcudG9tbA —— 可以放心分享、放进 Git
mode = "split"
config-file = ["secrets.toml", "?styles.toml"]
```

```toml
# -Ly5jb25maWcvc2lsay9zZWNyZXRzLnRvbWw —— 只放模型和 Key
[[ai.provider]]
name = "DeepSeek"
protocol = "openai"
base-url = "https://api.deepseek.com/v1"
api-key = "sk-..."
model = "deepseek-chat"
```

规则（载入逻辑写成纯函数，必须测试）：

- **位置**：`config-file` 只能写在顶层（任何 `[表]` 之前）；写在表里记问题并忽略。值可以是一个字符串或字符串数组。
- **路径**：相对路径按**写这条引用的文件**所在目录解析；支持 `~/` 和绝对路径。开头加 `?` 表示可选：文件不存在时不报问题；不加 `?` 时不存在要报问题。
- **嵌套**：被引用的文件里也可以写 `config-file`，最多 3 层。按真实路径（解析符号链接后）检测循环引用，出现循环或超过层数时记问题并跳过那一条。
- **载入顺序**：先主文件，再按数组顺序逐个载入被引用文件（每个被引用文件里的引用，在它自己之后、下一个兄弟之前展开，即深度优先）。
- **合并**：把所有文件当成按上面顺序拼在一起的一个文件，规则不变：
  - 同一个设置（比如 `mode`、`[link] browser`）在两个文件里都写了：保留**先出现**的，记问题。
  - `[[image-template]]`、`[[ai.provider]]`、`[[ai.action]]`、`[[ai.style]]` 按顺序接在一起，再走 4.1 的合并规则；跨文件同名同样保留先出现的并记问题。
- **问题提示带文件名**：主文件以外的问题写成 `secrets.toml 第 3 行：…`；文件名用相对主配置目录的路径，不在该目录下的写 `~/` 开头的路径。
- **任何一个文件**出现多行字符串没闭合（整体作废的情况），整份配置都按「保留上一次成功的配置」处理。
- **贴纸等相对路径**按定义它的那个文件所在目录解析（4 节已有规则，这里强调跨文件也一样）。
- **权限修正和监视**覆盖所有载入成功的文件：每个文件都按 7 节检查权限；监视所有这些文件所在的目录，任何一个变了都整体重新载入。
- 「存为方向」只追加到**主文件**。

## 4. 图片模板搬进配置

图片模板功能还没发布（`Templates/`、`ImageTemplate.swift` 都未提交），直接改，不用做迁移。

- 删除 JSON 模板文件和个人模板目录（`~/Library/Application Support/Silk/Templates/`）的全部逻辑。
- 内置的 5 个模板（雾蓝、专业汇报、星途径、暖笺、素白）改写成 `default-config.toml` 里的 `[[image-template]]`，字段和取值范围与现在 `ImageTemplate` 的校验一致，键名改成 kebab-case，颜色拍平：

```toml
[[image-template]]
name = "星途径"            # 名称即标识，在同类里唯一
layout = "report"          # plain / card / report
decoration = "none"        # none / mist / hills / band
font = "sans"              # sans / serif
font-size = 18             # 14–24
line-height = 1.76         # 1.4–2.2
padding = 48               # 24–80
sticker = "xiaoxin.png"    # 相对路径按这份配置文件所在目录解析；也可以写绝对路径或 ~/ 开头
# header-sticker = ""
text-color = "#20324F"
secondary-color = "#516580"
heading-color = "#102754"
accent-color = "#0054FF"
link-color = "#0054FF"
line-color = "#D9E5F9"
fill-color = "#EEF4FF"
highlight-color = "#FFE9A2"
# 另有 paper-color、frame-start-color、frame-middle-color、frame-end-color
```

- 原 JSON 里的 `order` 去掉：**文件里的先后就是菜单顺序**。
- 原 JSON 里的 `id` 去掉，统一用 `name` 标识。

### 4.1 内置与用户配置的合并规则

图片模板、AI 方向、AI 风格三类都用同一套规则（写成一个通用函数）：

1. 先放内置项（`builtin-xxx = false` 时没有内置项）。
2. 用户写的项和某个内置项同名：**逐字段覆盖**，没写的字段沿用内置值，位置不变。所以只改星途径的强调色，写 `name` 和 `accent-color` 两行就够了。
3. 用户写的新名字：按文件里的顺序排在内置项后面。
4. 任一项写 `enabled = false`：不显示。
5. 用户文件里同名写了两次：保留第一个，记问题。
6. 合并后再校验；校验不过的项整项不显示，记问题。

### 4.2 导出图片表单

「模板库」弹出菜单改为：

- 「拷贝当前模板配置」：把当前模板合并后的完整 `[[image-template]]` 段落拷到剪贴板，用户粘进自己的配置改名、改色即可。
- 「打开配置文件」
- 「重新载入配置」（有问题时同现在一样显示 ⚠ 和问题列表）

模板下拉框默认选 `image-export.template`，为空时用上次的；格式默认 `image-export.format`。

### 4.3 文件调整

- `Templates/*.json` 删除；`Templates/xiaoxin.png` 移到 `Resources/Config/xiaoxin.png`。
- `Templates/README.md` 和 `Templates/Previews/` 保留作为说明和预览图，README 改成讲 `[[image-template]]` 写法（字段表沿用现在的，键名换成 kebab-case）。
- `scripts/build-app.sh`：去掉 `Templates/` 的 rsync，改为把 `Resources/Config/` 整个拷进 `Contents/Resources/Config/`。
- `Tests/SilkTests/ImageTemplateTests.swift` 改成测配置里的模板（校验范围、合并规则、贴纸路径解析、PNG 检查），原有的校验用例保留意思。

## 5. AI 配置段

具体用法见 AI 方案，这里只定格式。`default-config.toml` 里带内置方向和风格，模型一个都不带（只在注释里给各服务商示例）。

```toml
[ai]
default-provider = ""      # 默认模型名；空 = 第一个
builtin-actions = true
builtin-styles = true

[[ai.provider]]
name = "DeepSeek"          # 在同类里唯一
protocol = "openai"        # openai / anthropic
base-url = "https://api.deepseek.com/v1"
api-key = "sk-..."         # 本地模型可以不写
model = "deepseek-chat"
# max-tokens = 16000       # 256–200000
# temperature = 0.3        # 0–2；不写就不发送；anthropic 协议忽略
# timeout = 180            # 秒，10–1800

[[ai.action]]              # 方向
name = "整理排版"
hint = "理顺标题层级、分段和列表，不改写句子"   # 鼠标悬停提示，可省略
keybind = "ctrl+opt+1"     # 可省略
prompt = """
整理结构和格式：理顺标题层级，合理分段，把并列内容整理成列表，
统一中英文之间的空格和中文标点，修正错别字。不改写句子，不增删内容。
"""

[[ai.style]]               # 风格
name = "公众号"
hint = "亲切、短段落、小标题有信息量"
prompt = """
……
"""
```

- `ai.provider` 没有内置项，不参与合并，只检查重名。
- `api-key` 只在配置文件里（主文件或被引用的文件）。

### 5.1 从环境变量读 Key：`api-key = "env:变量名"`

```toml
[[ai.provider]]
name = "DeepSeek"
api-key = "env:DEEPSEEK_API_KEY"
# …
```

- 以 `env:` 开头时，后面是环境变量名，必须匹配 `[A-Za-z_][A-Za-z0-9_]*`，否则记问题、这个模型不可用。真实 Key 以 `env:` 开头的情况不考虑。
- **注意 macOS 的限制**：从程序坞或 Finder 启动的应用**拿不到** `~/.zshrc` 里 `export` 的变量。所以取值分两步：
  1. 先看 Silk 进程自己的环境变量（从终端 `open -a Silk` 启动，或用 `launchctl setenv` 设过的，能直接拿到）。
  2. 拿不到时，用用户的登录 shell 查一次：`$SHELL -l -i -c 'printenv "$1"' silk 变量名`（变量名作为参数传入，**不要拼进命令字符串**；`$SHELL` 为空时用 `/bin/zsh`）。在后台线程运行，标准输入接 `/dev/null`，5 秒超时，超时就结束进程；只取标准输出，去掉末尾换行。
- **只在真正要发请求时取值**（点「开始」、点快捷方向），载入配置时不跑 shell。取到的值在本次运行内缓存，重新载入配置时清空缓存。
- 两步都没拿到：这次请求报错「没有找到环境变量 DEEPSEEK_API_KEY。请确认它已在 shell 配置里 export，或者直接把 Key 写进配置文件」。

### 5.2 Key 的保护

- `api-key` 的值，不管是直接写的还是从环境变量取到的，都不能出现在 `UserDefaults`、日志、`DebugHooks`、错误提示里；界面上需要显示时只显示前 3 位和后 4 位（`sk-…a1b2`）。

### 5.3 方向和风格

- 方向和风格的合并、隐藏、排序按 4.1。`prompt` 为空的项不显示，记问题。

## 6. 快捷键

### 6.1 这一版：只做 AI 方向的 `keybind`

这一版只有 `[[ai.action]]` 的 `keybind` 字段可以设快捷键，其他菜单快捷键保持写死在 `MainMenu.swift` 里，不变。

- 写法：修饰键 `cmd`、`shift`、`opt`（同义 `alt`）、`ctrl` 加一个键，用 `+` 连接，不分大小写。键可以是单个字母或数字，或者名字：`f1`–`f12`、`comma`、`period`、`equal`、`minus`、`slash`。至少要有一个修饰键，且不能只有 `shift`。
- 带 `shift` 的符号键按美式键盘换算成按出来的字符（`cmd+shift+equal` → `+`），原因见 `MainMenu.swift` 里的注释。
- **冲突**：和菜单栏里已有的任何快捷键（包括「格式」菜单和本方案新增的 `⌘,`、`⇧⌘,`、AI 方案的 `⌃⌘A`）重复时，这个方向不设快捷键，记问题「第 N 行：ctrl+cmd+a 已被「整理与改写…」占用」。两个方向绑了同一个键，保留先出现的，记问题。冲突检查直接遍历 `NSApp.mainMenu` 的现有快捷键，不维护一份写死的表。
- 实现放在 `Keybind.swift`：解析写法（纯函数）、和现有菜单比对冲突、套到「AI」菜单和右键「AI 改写」子菜单的方向项上。重新载入配置时重建。

### 6.2 下一版：`[keybind]` 改任意菜单快捷键

这一版**不实现**，只在这里定好方向，免得以后返工：

- 写法同 6.1，增加 `""` 表示去掉快捷键。
- 给每个可绑定的菜单项一个固定的动作名（如 `quick-open`、`export-pdf`、`heading-1`、`ai-rewrite`），`MainMenu` 建菜单时把动作名设成 `NSMenuItem.identifier`。**这一版建菜单时就把 identifier 设上**（顺手的事，不增加风险），下一版只需加套用逻辑。
- 撤销、拷贝、粘贴、查找、关闭窗口、退出等系统标准项不开放。
- 用户绑的键原来属于别的动作时，那个动作的快捷键自动去掉。

## 7. 菜单与交互

App 菜单「Silk」改为：

```
关于 Silk
检查更新…
────────
打开配置文件          ⌘,
重新载入配置          ⇧⌘,
查看默认配置
配置问题…             ← 只有当前有问题时出现
────────
设为默认 Markdown 打开方式
…（其余不变）
```

- **打开配置文件**：文件不存在时先建目录（权限 700）、写骨架（权限 600），然后用 `.toml` 的默认应用打开；没有默认应用时用「文本编辑」打开。
- **重新载入配置**：立即重读；有问题就弹出问题列表，没有问题就不打扰。
- **自动重新载入**：监视配置文件**所在目录**（编辑器多是原子替换保存，监视文件本身会丢事件），变化后防抖 0.3 秒重读。自动载入时，只有问题列表和上一次**不一样**才弹出，避免每存一次弹一次。
- **查看默认配置**：把 `default-config.toml` 拷到临时目录（只读权限），用同样方式打开。用户看了照着抄。
- **问题提示**：一个普通窗口（不是模态框），标题「配置文件有 N 处问题」，说明「这些项已忽略，其余设置照常生效」，逐行列出问题，按钮「打开配置文件」「好」。

**权限**：配置文件里有 API Key。读取时如果文件对组或其他人可读（`mode & 0o077 != 0`）就改成 600，目录同理改成 700。

### 7.1 首次生成的骨架

`Resources/Config/config-template.toml`，全部是注释，生成后不改变任何默认行为：

```toml
# Silk 配置文件
# 保存后自动生效，也可以在 Silk 里按 ⇧⌘, 重新载入。
# 所有配置项、默认值，以及内置的图片模板、AI 方向和风格：菜单「Silk → 查看默认配置」。
# 这个文件里会有 API Key，不要放进 Git 仓库或公开同步的文件夹。
# 想分享或放进 Git：把 [[ai.provider]] 挪到另一个文件，这里只留一行引用：
# config-file = ["secrets.toml"]

# mode = "split"
# appearance = "dark"
# editor-font-size = 16

# [link]
# browser = "Google Chrome"

# AI 模型，可以写多个，用 [ai] default-provider 指定默认
# [[ai.provider]]
# name = "DeepSeek"
# protocol = "openai"
# base-url = "https://api.deepseek.com/v1"
# api-key = "sk-..."              # 或 "env:DEEPSEEK_API_KEY"，从环境变量读
# model = "deepseek-chat"

# 自己的写作方向（风格用 [[ai.style]]，写法相同）
# [[ai.action]]
# name = "会议纪要"
# prompt = """
# 整理成会议纪要：议题、结论、待办（负责人、截止时间）。
# """
```

`default-config.toml` 末尾用注释列出全部服务商示例（见 AI 方案 3.1 的表）。

## 8. 代码结构

| 文件 | 职责 |
| --- | --- |
| `ConfigParser.swift` | TOML 子集解析，输出带行号的表结构和语法问题 |
| `SilkConfig.swift` | 强类型配置（各段一个 struct）、默认值、校验、内置与用户合并（4.1）、贴纸路径解析 |
| `ConfigStore.swift` | `@MainActor`：路径、载入（默认 + 用户 + `config-file` 引用，引用展开写成纯函数）、保留上次成功配置、监视所有相关目录、发 `Notification.Name.silkConfigDidChange`、写骨架、权限修正、末尾追加一段 |
| `ConfigIssuesWindow.swift` | 问题列表窗口 |
| `Keybind.swift` | 解析按键写法、和现有菜单比对冲突（6.1）；套到 AI 方向菜单项的部分在 AI 方案里做 |
| `EnvironmentValue.swift` | `env:` 取值：进程环境 → 登录 shell，超时、缓存（5.1） |
| `Resources/Config/default-config.toml` | 默认配置兼参考文档 |
| `Resources/Config/config-template.toml` | 首次生成的骨架 |
| `Resources/Config/xiaoxin.png` | 星途径模板贴纸 |

要改的现有文件：`MainMenu.swift`（新菜单项；给每个带快捷键的菜单项设 `identifier`，为 6.2 做准备）、`AppDelegate.swift`（载入配置、菜单动作、外观）、`DocumentViewController.swift`（模式、缩放、字号读配置，按 3.2 规则）、`MarkdownHighlighter.swift`（自定义字体）、`RecentItems.swift`（条数读配置）、`WorkspaceWindowController.swift`（`openLink` 按 `[link]` 处理，判断逻辑抽成纯函数）、`ImageTemplate.swift` / `ImageExportSheet.swift`（第 4 节）、`scripts/build-app.sh`、`README.md`。

`ConfigStore` 的根目录、`UserDefaults`、`Bundle` 都通过初始化参数注入，测试里用 `TempDir`，**不碰真实的 `~/.config/silk/`**。`main.swift` 里已有的 profile 机制（`SILK_PROFILE`）也要让配置路径跟着隔离：设置了 profile 时用 `~/.config/silk/profiles/<profile>/config.toml`，方便开发调试。

## 9. 测试

`ConfigParserTests.swift`

- 每种支持的值和表头；`[[a.b]]` 追加；多行字符串（含首个换行去掉、`\` 转义、CRLF）；注释在字符串内外。
- 单行字符串数组（含末尾逗号、单双引号混用）；数字数组、跨行数组报「暂不支持」。
- 逐行恢复：未加引号的值、缺 `=`、内联表 / 带点键报「暂不支持」，后面的行照常解析；错误表头后的行被忽略直到下一个表头；重复键保留第一个。
- 多行字符串没闭合 → 整体失败。
- 问题带正确行号。

`SilkConfigTests.swift`

- **`default-config.toml` 解析后零问题**，且各项默认值与代码里的常量一致（防止文档和代码不一致）。
- 范围和枚举校验、未知键、`zoom` 取最近档位。
- 合并规则 4.1 每条一例（同名逐字段覆盖、新增排后、`enabled = false`、`builtin-xxx = false`、用户重名）。
- 贴纸路径：相对路径按所在配置文件目录解析、`~/`、绝对路径、不存在、不是 PNG。
- 3.2 的字号 / 缩放规则。
- `[link]` 判断函数：给 URL 和配置，返回「在 Silk 打开 / 默认应用 / Finder 显示 / 指定浏览器」。

`ConfigStoreTests.swift`

- 文件不存在 = 默认配置；`XDG_CONFIG_HOME`；profile 路径。
- 写骨架后权限 700 / 600，骨架解析后零问题且与默认配置等价。
- 权限过宽时读取后被改成 600。
- 运行中写坏（多行字符串没闭合）后重新载入，保留上一次成功的配置。
- 文件被原子替换后收到变化通知（可以直接调用重读入口，监视部分做一个集成测试即可）。
- 末尾追加一段后，原内容逐字节不变，新段能被解析。
- `config-file`：相对路径按引用者所在目录解析、`~/`、`?` 可选与必需文件缺失、写在表里被忽略、深度优先顺序、3 层上限、循环引用（含符号链接绕回）、跨文件同名设置和同名 `[[ai.provider]]` 保留先出现的、问题带文件名、被引用文件里多行字符串没闭合时整体保留上次成功配置、被引用文件权限过宽被修正、被引用文件变化触发重新载入。

`EnvironmentValueTests.swift`

- 变量名校验（含 `env:` 后为空、带空格、带 `$`）。
- 进程环境里有值时不跑 shell（shell 执行部分抽成协议，测试注入假的实现并计数）。
- 进程环境没有时走 shell；shell 超时、退出码非 0、输出为空时报 5.1 的错误。
- 缓存：同一变量只查一次；重新载入配置后清空。
- 变量名以参数传入：注入实现收到的命令行里变量名不在 `-c` 的脚本字符串中。

`KeybindTests.swift`

- 写法解析（大小写、`alt` 同义、shift 符号换算、没有修饰键或只有 `shift` 报问题、非法键名报问题）。
- 冲突检查：给一个带快捷键的测试菜单，和已有项冲突时报出被谁占用；两个方向同键保留先出现的。

现有测试全部继续通过；`ImageTemplateTests` 按 4.3 改写。

## 10. 实施顺序

每步一次提交，都能编译、测试通过：

1. 解析器、`SilkConfig`、`ConfigStore`、两份 TOML 资源、问题窗口、App 菜单四项 + 测试。
2. 显示、最近打开、链接三段接入。
3. 图片模板搬进配置（第 4 节），更新 `Templates/README.md`。
4. `config-file` 引用和 `env:` 取值。
5. `Keybind.swift`（解析和冲突检查）、给菜单项设 identifier。
6. README：新增「配置」一节（路径、生效方式、所有配置项的表、合并规则、`config-file` 拆分示例、`env:` 写法及「从程序坞打开时读不到 shell 变量」的说明），删掉旧的个人模板文件夹说明，快捷键表加 `⌘,`、`⇧⌘,`。

提交信息沿用仓库格式（`✨feat: …`），用中文。

## 11. 验收清单

- [ ] `swift build` 无新增警告，`swift test` 全部通过，`scripts/build-app.sh` 能打包，包里有 `Contents/Resources/Config/`。
- [ ] 没有 `~/.config/silk/` 时启动，一切同改动前；`⌘,` 生成骨架（权限 700 / 600）并在编辑器打开。
- [ ] 写 `appearance = "dark"` 保存，不用任何操作窗口立刻变深色。
- [ ] 写 `editor-font-size = 18`：立即生效；再按 `⌥⌘=` 调到 19，重启后仍是 19；把配置改成 16，立即变成 16。
- [ ] 写 `mode = "read"`：新打开的文档都是阅读模式。
- [ ] 写 `mode = split`（没加引号）：弹出问题窗口指出行号和正确写法，其他设置照常生效。
- [ ] 写一半的多行字符串保存：已生效的设置不被打回默认。
- [ ] `[recent] files = 3`：最近打开只剩 3 个文件。
- [ ] `[link] browser = "Safari"`（默认浏览器不是 Safari 时）：网页链接在 Safari 打开；写一个不存在的浏览器名，报问题并用默认浏览器。
- [ ] 配置里只写 `name = "星途径"` 和 `accent-color`：导出图片里星途径只变了强调色；`enabled = false` 后星途径消失；新增一个模板排在最后。
- [ ] 「拷贝当前模板配置」粘进配置、改名后，出现一个新模板，外观和原模板一样。
- [ ] 把 `[[ai.provider]]` 挪进 `secrets.toml`，主文件写 `config-file = ["secrets.toml"]`：模型照常可用；改 `secrets.toml` 保存后自动生效；`secrets.toml` 权限被修正为 600。
- [ ] `config-file = ["nope.toml"]` 报问题，`["?nope.toml"]` 不报；两个文件互相引用时报循环且不卡死。
- [ ] 主文件和 `secrets.toml` 都写了 `mode`：用主文件的，问题列表里写明 `secrets.toml` 第几行被忽略。
- [ ] 写了 `[keybind]`：提示「之后的版本支持」，其他设置照常。
- [ ] 「查看默认配置」打开的文件是只读的，内容包含所有配置项和内置模板 / 方向 / 风格。
- [ ] `defaults read com.erjinzhi.silk` 里看不到任何 API Key。
