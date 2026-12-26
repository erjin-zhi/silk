# Silk 配置指南

按 `⌘,` 或选择「Silk → 打开配置文件」，用文本编辑器修改 `~/.config/silk/config.toml`。首次打开时会生成一份带注释的示例；文件不存在或为空时使用默认值，只需填写想修改的项。

「Silk → 查看默认配置」可打开[完整默认配置](../Resources/Config/default-config.toml)的只读副本。仓库根目录还提供了一份可直接套用的 [config.example.toml](../config.example.toml)（不含真实 Key，模型 Key 通过 `env:变量名` 引用环境变量）。

如果将环境变量 `XDG_CONFIG_HOME` 设为绝对路径，配置文件位于 `$XDG_CONFIG_HOME/silk/config.toml`。

## 示例

下面的配置让之后打开的文档进入阅读模式，编辑时用 18 pt 字号，只保留最近 3 个文件，网页链接用 Safari 打开：

```toml
mode = "read"
editor-font-size = 18

[recent]
files = 3

[link]
browser = "Safari"
```

保存约 0.3 秒后自动重读，也可按 `⇧⌘,` 手动重读。出现错误时，「Silk → 配置问题…」会列出行号，来自引用文件的问题还会标出文件名。写错的项会被跳过，其他设置照常生效。

## 配置项

使用 UTF-8 编码的 TOML。顶层键写在所有表之前；暂不支持带点的键、内联表和跨行数组。

| 所在位置 | 键 | 默认值 | 可选值与生效方式 |
| --- | --- | --- | --- |
| 顶层 | `config-file` | 无 | 引用一个文件或一行字符串数组，保存后自动重读 |
| 顶层 | `mode` | `"last"` | `last` 单文件优先阅读、文件夹沿用上次模式；也可固定为 `read`、`split` 或 `source` |
| 顶层 | `appearance` | `"system"` | `system` 跟随系统、`light` 浅色、`dark` 深色。立即生效，导出和打印始终用浅色 |
| 顶层 | `zoom` | `1.0` | 整体缩放，可选 `0.75`、`0.85`、`0.92`、`1`、`1.1`、`1.2`、`1.35`、`1.5`、`1.75`、`2` |
| 顶层 | `editor-font-size` | `15` | 编辑区字号，11–28 的整数 |
| 顶层 | `editor-font` | `""` | 已安装的字体名（如 `"JetBrains Mono"`），留空或找不到时用系统等宽字体 |
| `[recent]` | `folders` / `files` | `5` / `10` | 文件夹和文件各保留 0–30 条，0 清空该组 |
| `[link]` | `markdown` | `"silk"` | 本地 Markdown 链接用 `silk` 在当前应用打开，或用 `system` 交给默认应用 |
| `[link]` | `file` | `"system"` | 其他本地文件用 `system` 交给默认应用，或用 `finder` 在 Finder 中显示 |
| `[link]` | `browser` | `""` | 网页链接可指定浏览器名称或 bundle ID（如 `"Google Chrome"`），留空用默认浏览器 |
| `[image-export]` | `template` | `""` | 默认模板名，留空沿用上次选择 |
| `[image-export]` | `format` | `"png"` | `png` 或 `jpeg` |
| `[image-export]` | `builtin-templates` | `true` | 设为 `false` 时，图片和 PDF 都只使用自定义模板，PDF 仍可选「标准」 |
| `[pdf-export]` | `template` | `""` | 留空沿用上次导出 PDF 的模板，`"标准"` 表示不套模板 |
| `[pdf-export]` | `page` | `"long"` | `long` 整页，`a4` A4 分页；「标准」始终分页 |
| `[[image-template]]` | `name`、`enabled` 等 | 内置 7 款 | 每个模板单独写一段，详见[模板库](../Templates/README.md) |

## 自定义图片与 PDF 模板

在图片或 PDF 导出表单中选好模板，点「模板库 → 拷贝当前模板配置」，粘贴到配置末尾改名即可新增。写同名段落可逐字段覆盖内置模板：

```toml
[pdf-export]
template = "专业汇报"
page = "a4"

[[image-template]]
name = "专业汇报"
accent-color = "#15675C"

[[image-template]]
name = "暖笺"
enabled = false
```

| `[[image-template]]` 字段 | 可选值或含义 |
| --- | --- |
| `name`、`enabled` | 名称必填，`enabled` 默认 `true`，设为 `false` 可隐藏 |
| `layout`、`decoration` | 布局：`plain` / `card` / `report`；装饰：`none` / `mist` / `hills` / `band` |
| `font`、`font-size`、`line-height`、`padding` | 字体：`sans` / `serif`；字号 14–24 px；行高 1.4–2.2；左右内边距 24–80 px |
| `sticker`、`header-sticker` | 页尾、页首 PNG 贴纸路径（最大 16 MiB），空字符串可移除内置贴纸 |
| `text-color`、`secondary-color`、`heading-color`、`accent-color`、`link-color` | 正文、次要文字、标题、强调色、链接（`"#RRGGBB"`） |
| `line-color`、`fill-color`、`highlight-color`、`paper-color` | 分隔线、底纹、高亮和纸面颜色 |
| `frame-start-color`、`frame-middle-color`、`frame-end-color` | 卡片渐变的起始、中间和结束颜色 |

## 拆分文件与 API Key

用顶层 `config-file` 可将模板、模型与 Key 分开存放。开头加 `?` 表示文件不存在时不提示：

```toml
# ~/.config/silk/config.toml
config-file = ["?templates.toml", "secrets.toml"]
mode = "split"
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

主文件优先，最多向下引用 3 层；Silk 会自动收紧配置目录下包含密钥文件的权限为 `600`。`env:变量名` 会优先查进程环境，找不到时通过登录 shell 查询并缓存（修改环境变量后按 `⇧⌘,` 刷新）。

## AI 改写配置

Silk 不预设模型和账号，在配置文件中添加 `[[ai.provider]]` 即可启用（支持 OpenAI / Anthropic 兼容接口及 Ollama、LM Studio 等本地服务）：

```toml
[ai]
default-provider = "DeepSeek"

[[ai.provider]]
name = "DeepSeek"
protocol = "openai"
base-url = "https://api.deepseek.com/v1"
api-key = "env:DEEPSEEK_API_KEY"
model = "deepseek-chat"
max-tokens = 16000
timeout = 180
```

| 所在位置 | 键 | 用法 |
| --- | --- | --- |
| `[ai]` | `default-provider` | 填模型的 `name`，留空选第一个 |
| `[ai]` | `system-prompt` | 自定义系统提示词，支持 `"""` 多行；输出格式约束由 Silk 固定追加 |
| `[ai]` | `context-limit` | 改选区时附带全文的字数上限（0–1000000，默认 `20000`，`0` 只发选区） |
| `[[ai.provider]]` | `name` / `model` | 必填。小窗内显示的唯一名称与服务商模型名 |
| `[[ai.provider]]` | `protocol` | 必填。`openai`（Chat Completions）或 `anthropic`（Messages），需支持流式输出 |
| `[[ai.provider]]` | `base-url` | 必填。HTTPS 地址（仅本机允许 HTTP），自动补齐接口路径 |
| `[[ai.provider]]` | `api-key` | 直接填 Key 或 `env:变量名`，本机模型可省略 |
| `[[ai.provider]]` | `max-tokens` | 输出上限（256–200000，默认 `16000`） |
| `[[ai.provider]]` | `timeout` | 超时秒数（10–1800，默认 `180`） |
| `[[ai.provider]]` | `temperature` | 0–2，省略时不发送（`anthropic` 协议下忽略） |
