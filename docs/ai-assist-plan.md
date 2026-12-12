# Silk AI 整理与改写：实施方案

> 交给 Codex 开发，完成后由 Claude 验收。**依赖 [统一配置文件方案](config-plan.md)，那份先做完再做这份。** 本文没写到的细节，沿用仓库现有写法（`DiffSheet`、`ImageExportSheet`）。

## 1. 目标与范围

在 Silk 里打开一篇文案（Markdown），选中一部分或者整篇，挑一个**方向**（整理排版、润色、精简……），可以再叠加一种**风格**（公众号、正式汇报……），让 AI 改写。结果**先看差异，确认后再替换**进编辑器，`⌘Z` 一次撤销。

- 方向和风格都有内置的常用项，可以一键选中；用户在配置文件里加、改、隐藏，不用改代码。
- 模型由用户在配置文件里自己写（地址、Key、模型名），不内置任何账号，**没有设置窗口**。

只实现两种协议，就能覆盖几乎所有模型：

| 协议 | 覆盖 | 请求地址 |
| --- | --- | --- |
| `openai`（Chat Completions） | OpenAI、DeepSeek、通义千问（百炼）、Kimi、智谱、豆包（火山方舟）、硅基流动、OpenRouter、Gemini（兼容接口）、Ollama、LM Studio 等 | `{base-url}/chat/completions` |
| `anthropic`（Messages） | Claude 官方接口，以及兼容 Anthropic 协议的中转 | `{base-url}/v1/messages` |

**这一版不做**：多轮对话 / 聊天侧栏、自动补全、超长文档分段并发、工具调用、图片输入、按文件夹批量处理、拉取模型列表、费用统计。不引入任何第三方依赖（不用 OpenAI / Anthropic SDK，直接用 `URLSession`）。

## 2. 配置

全部写在 `~/.config/silk/config.toml`（或它用 `config-file` 引用的文件）的 `[ai]`、`[[ai.provider]]`、`[[ai.action]]`、`[[ai.style]]` 里，格式、合并规则、`env:` 取 Key、Key 的保护见配置方案第 3.4、4.1、5 节。本节只补充 AI 专属的内容。

### 2.1 服务商示例

写在 `default-config.toml` 末尾的注释里，用户照抄后填 Key 和模型名：

| 服务商 | protocol | base-url | model 示例 |
| --- | --- | --- | --- |
| OpenAI | openai | `https://api.openai.com/v1` | `gpt-5.1` |
| DeepSeek | openai | `https://api.deepseek.com/v1` | `deepseek-chat` |
| 通义千问（阿里云百炼） | openai | `https://dashscope.aliyuncs.com/compatible-mode/v1` | `qwen-plus` |
| Kimi（Moonshot） | openai | `https://api.moonshot.cn/v1` | `kimi-k2-turbo-preview` |
| 智谱 GLM | openai | `https://open.bigmodel.cn/api/paas/v4` | `glm-4.6` |
| 豆包（火山方舟） | openai | `https://ark.cn-beijing.volces.com/api/v3` | 接入点 ID |
| 硅基流动 | openai | `https://api.siliconflow.cn/v1` | `Qwen/Qwen3-32B` |
| OpenRouter | openai | `https://openrouter.ai/api/v1` | `anthropic/claude-sonnet-5.5` |
| Gemini | openai | `https://generativelanguage.googleapis.com/v1beta/openai` | `gemini-2.5-flash` |
| Claude（Anthropic） | anthropic | `https://api.anthropic.com` | `claude-sonnet-5-5` |
| Ollama（本机） | openai | `http://localhost:11434/v1` | `qwen3:14b` |
| LM Studio（本机） | openai | `http://localhost:1234/v1` | 本机加载的模型名 |

### 2.2 内置方向和风格

写进 `default-config.toml`，文件里的先后就是显示顺序。Codex 按下表的意思写 `prompt`：方向 2–4 行；风格 10–20 行，写清语气、句长、段落、标题、禁用表达，不写空话。每项都写一句 `hint`。

| 方向 | keybind | prompt 要点 |
| --- | --- | --- |
| 整理排版 | `ctrl+opt+1` | 理顺标题层级，合理分段，并列内容整理成列表，统一中英文空格和中文标点，修正错别字；不改写句子，不增删内容 |
| 润色 | `ctrl+opt+2` | 不改变原意和结构，让表达更通顺、准确、简洁，修正语病和错别字 |
| 精简 | `ctrl+opt+3` | 删去重复、空泛和可有可无的表述，保留全部关键信息，篇幅压缩到原来的六到七成 |
| 扩写 | `ctrl+opt+4` | 在原有观点和事实范围内补充过渡、解释和例子；不新增原文没有的事实、数据 |
| 提炼要点 | `ctrl+opt+5` | 提炼成层级清楚的要点列表，每条一句话，保留关键数字 |

| 风格 | prompt 要点 |
| --- | --- |
| 公众号 | 亲切有节奏感，短段落，小标题有信息量，适度加粗，不用网络烂梗和夸张营销词 |
| 小红书 | 第一人称分享口吻，开头一句抓人，短句分行，适量 emoji，结尾可加 3–5 个话题标签；不写「最」「第一」「保证」等绝对化用语 |
| 正式汇报 | 客观简洁，结论先行，数据和结论对应，少形容词，不用口语和感叹号 |
| 口语化 | 像对人说话，短句，去掉书面套话，适合口播和短视频 |

用户想改内置项时，只写同名的一段和要改的字段；想隐藏就写 `enabled = false`；想全部不要就 `builtin-actions = false`。

### 2.3 配置项校验

在配置方案的校验框架里加上：

| 字段 | 规则 |
| --- | --- |
| `ai.provider.name` | 必填，同类唯一 |
| `ai.provider.protocol` | `openai` / `anthropic`，必填 |
| `ai.provider.base-url` | 必填，规则见 6.1 |
| `ai.provider.model` | 必填 |
| `ai.provider.api-key` | 可选；`env:变量名` 从环境变量读（配置方案 5.1），变量名不合法时整项不可用 |
| `ai.provider.max-tokens` | 256–200000，默认 16000 |
| `ai.provider.temperature` | 0–2，不写不发送；anthropic 协议写了记一条问题「anthropic 协议不支持 temperature，已忽略」 |
| `ai.provider.timeout` | 10–1800 秒，默认 180 |
| `ai.default-provider` | 找不到同名模型时记问题，用第一个 |
| `ai.action` / `ai.style` 的 `name`、`prompt` | 必填；`prompt` 上限 64 KiB |

不合格的模型整项不显示，记问题。

## 3. 用户怎么用

### 3.1 范围

编辑器里有选区（非阅读模式且选区长度 > 0）就默认只处理选区；没有选区就处理全文。表单里有选区时可以在「选中部分 / 全文」之间切换。

### 3.2 两种入口

1. **快捷入口**（一步到位）：菜单栏「AI」菜单上半部分和编辑器右键菜单的「AI 改写」子菜单，直接列出所有方向。点一个方向 → 打开表单、选好这个方向、风格沿用上次的选择 → **立刻开始生成**。方向的 `keybind` 用配置方案 `Keybind.swift` 解析和查冲突后，套到这两处菜单的方向项上；有冲突的方向照常显示，只是没有快捷键。
2. **完整入口**：「AI → 整理与改写…」`⌃⌘A`（动作名 `ai-rewrite`），打开表单，自己挑好再点「开始」。

「AI」菜单放在「格式」和「显示」之间，每次打开时按当前配置刷新（`NSMenuDelegate.menuNeedsUpdate`）：

```
AI
├─ 整理排版            ⌃⌥1
├─ 润色                ⌃⌥2
├─ …
├─ ────────
├─ 整理与改写…          ⌃⌘A
├─ ────────
└─ 打开配置文件         ⌘,
```

没有任何模型时，方向项仍然显示；点了打开表单，表单里提示去配置。

### 3.3 表单

`AIRewriteSheet`，尺寸参照 `DiffSheet` 的 780×560：

```
┌ AI 整理与改写 ─────────────────────────────────────────────────┐
│ 范围  (●选中部分 12 行  ○全文 1,830 字)                          │
│ 方向  [整理排版][润色][精简][扩写][提炼要点][更多 ▾]              │
│ 风格  [无][公众号][小红书][正式汇报][口语化][更多 ▾]              │
│ 补充  [ 例如：控制在 500 字以内；保留第二段的比喻    ] [存为方向…] │
│ 模型  [DeepSeek ▾]   将发送到 api.deepseek.com                   │
│ ┌───────────────────────────────────────────────────────────┐ │
│ │ 生成中：流式显示 AI 输出的原文                              │ │
│ │ 完成后：默认显示差异，可切换「差异 / 结果」                  │ │
│ └───────────────────────────────────────────────────────────┘ │
│                          [取消] [拷贝结果] [重新生成] [开始/替换] │
└─────────────────────────────────────────────────────────────────┘
```

- **方向、风格都是一键单选的按钮组**（`NSSegmentedControl`，`.selectOne`）：按配置顺序显示前 5 个，其余放进「更多 ▾」；从「更多」选中的项临时替换按钮组最后一格。风格第一格固定是「无」。鼠标悬停显示 `hint`。
- **方向可以不选**：再点一次已选中的方向就取消，这时只按「补充要求」改写；方向和补充要求都为空时「开始」置灰。
- **存为方向…**：弹出输入框填名字，把补充要求作为一段 `[[ai.action]]` **追加到配置文件末尾**（配置方案的「末尾追加」接口，前面空一行、加一行注释 `# 在 Silk 里「存为方向」添加于 2026-12-12`，`prompt` 用 `'''` 字面多行字符串，内容里含 `'''` 时改用 `"""` 并转义）。与已有方向重名时提示「已有同名方向，换个名字」，不覆盖。追加后重新载入配置，按钮组里立刻出现。
- 「更多 ▾」菜单底部有「打开配置文件」。
- **模型**：配置里的所有模型，默认选上次用的，没有就选 `default-provider`。没有任何模型时，中间区域显示「还没有配置 AI 模型。在配置文件里添加 [[ai.provider]]，保存后回到这里即可。」和「打开配置文件」按钮，不能开始；配置文件保存后（收到 `silkConfigDidChange`）表单自动刷新。
- 「将发送到 …」显示目标主机名，让用户清楚文档会发给谁。
- 流程：点「开始」→ 按钮变「停止」，中间区域流式显示 → 完成后自动切到差异视图，主按钮变「替换」（回车）→ 点「替换」写回编辑器并关闭表单。「重新生成」用当前参数再跑一次（生成后改了方向、风格也可以直接重新生成）。「取消」/ Esc 随时关闭并中止请求。
- 方向、风格、模型的选择记在 `UserDefaults`（只记名字），下次打开沿用；记住的项没了就回到默认。
- 出错时在中间区域显示错误（6.4），可以改参数后重试。

## 4. 代码结构

新增文件都放在 `Sources/Silk/`：

| 文件 | 职责 | 依赖界面？ |
| --- | --- | --- |
| `AIClient.swift` | URL 规范化、构造请求、发请求、解析 SSE 流 | 否 |
| `AIPrompt.swift` | 系统提示词、组装消息、结果清理（去围栏、拆 / 拼 front matter）、「存为方向」生成的 TOML 文本 | 否 |
| `AIRewriteSheet.swift` | 整理与改写表单 | 是 |

AI 配置的类型和校验放进配置方案的 `SilkConfig.swift`（`AIConfig`、`AIProvider`、`AIPreset`）。

要改的现有文件：

- `MainMenu.swift`：新增「AI」菜单。
- `Keybind.swift`（配置方案已建）：加「套到 AI 方向菜单项」的函数。
- `MarkdownFormat.swift`：`menu(for:)` 里在格式菜单之后追加「AI 改写」子菜单（方向列表 + 「整理与改写…」），只在可编辑时出现。
- `WorkspaceWindowController.swift`：`aiRewrite(_:)`（完整入口）和 `aiQuickRewrite(_:)`（快捷入口，方向名放在 `NSMenuItem.representedObject`）；`validateMenuItem` 里的可用条件：有打开的文档、正文非空、窗口没有别的表单。
- `DocumentViewController.swift`：开始 / 结束 AI 改写的保护（第 7 节）、替换方法。
- `DiffSheet.swift`：把 `render()` 抽成可共用的函数给表单的差异视图用，不要复制一份。
- `Resources/Info.plist`：加 `NSAppTransportSecurity` → `NSAllowsLocalNetworking = true`（允许 `http://localhost`）。**不要**加 `NSAllowsArbitraryLoads`。
- `Resources/Config/default-config.toml`：`[ai]` 段、内置方向和风格、服务商示例注释。
- `README.md`：功能列表加「AI 整理与改写」；「配置」一节里加 AI 段的说明和一个完整示例；快捷键表加 `⌃⌘A`、`⌃⌥1`–`⌃⌥5`。

## 5. 提示词与结果处理（`AIPrompt.swift`）

### 5.1 系统提示词

固定一段，所有方向共用：

```
你是一名中文文案编辑。用户会给你一段 Markdown 文档和编辑要求，你只输出修改后的完整 Markdown，不要任何解释、前言、总结，也不要用代码块围住全文。
必须遵守：
- 保留原有事实、数字、日期、人名、专有名词、链接地址、图片地址，不得编造新信息。
- 代码块、行内代码、公式、表格里的数据原样保留。
- 保持原文的语言（中文就用中文）。
- 原文中的 [[双链]]、脚注标记、==高亮==、HTML 标签保持可用。
```

### 5.2 消息组装

- `system`：5.1 的系统提示词。
- `user`：按顺序拼，没有的部分整段省略：
  1. 选了方向：`【编辑要求：{方向名}】` + 方向的 `prompt`
  2. 选了风格：`【目标风格：{风格名}】` + 风格的 `prompt` + 一行「按这个风格调整措辞和语气，但仍遵守上面的保留规则。」
  3. 有补充要求：`【补充要求】` + 用户输入
  4. 处理的是选区：`【说明】这是一篇文档中的一段，只修改这一段，输出也只包含这一段。`
  5. `【文档】` 换行后接正文
- 只发一轮，不带历史。

### 5.3 front matter

全文处理时，文档开头的 YAML（`---` … `---`）/ TOML（`+++` … `+++`）文件头**不发给模型**，结果回来后原样拼回开头。选区处理不做这一步。写成纯函数并测试。

### 5.4 结果清理

- 结果整体被一对代码围栏包住时（首行是 `` ``` `` / `` ```markdown `` / `` ```md ``，末行是 `` ``` ``，中间没有同级围栏），去掉这对围栏。
- 去掉首尾多余空行；原文（选区）末尾有换行时，结果末尾也保证有一个换行，原文没有就不加。
- 只做这两件事，别的不动。写成纯函数并测试。

### 5.5 长度保护

- 发送前：正文超过 **60,000 字符**时，表单里提示「文档较长，可能超出模型上下文或被截断，建议选中一部分再处理」，但不禁止。
- 输出因长度被截断（6.3）时，不允许「替换」：主按钮置灰，提示「输出被截断，结果不完整。可以调大配置里的 max-tokens，或选中一部分再处理」，仍可「拷贝结果」。

## 6. 网络层（`AIClient.swift`）

### 6.1 URL 规范化

纯函数，必须有测试：

- 去首尾空白、去末尾 `/`。
- **openai**：已经以 `/chat/completions` 结尾就原样用；否则拼上 `/chat/completions`。
- **anthropic**：已经以 `/v1/messages` 结尾就原样用；以 `/v1` 结尾拼 `/messages`；否则拼 `/v1/messages`。
- 只接受 `https://`，以及主机为 `localhost`、`127.0.0.1`、`::1` 的 `http://`；其余在配置校验时就报「base-url 必须以 https:// 开头（本机地址除外）」。

### 6.2 请求格式

两种协议都**只用流式**（`stream: true`），`URLSession.bytes(for:)` 逐行读。超时用配置里的秒数（单次等待和整体任务都要管住）。

**openai**：

```
POST {base}/chat/completions
Authorization: Bearer {api-key}    ← 没有 api-key 时不发这个头
Content-Type: application/json

{
  "model": "{model}",
  "messages": [
    {"role": "system", "content": "..."},
    {"role": "user", "content": "..."}
  ],
  "stream": true,
  "max_tokens": 16000,             ← 用配置值
  "temperature": 0.3               ← 只有配置了才发
}
```

**anthropic**：

```
POST {base}/v1/messages
x-api-key: {api-key}
anthropic-version: 2026-10-21
Content-Type: application/json

{
  "model": "{model}",
  "system": "...",
  "messages": [{"role": "user", "content": "..."}],
  "max_tokens": 16000,
  "stream": true
}
```

- 发请求前先取 Key：`api-key` 是 `env:` 写法时调用配置方案的 `EnvironmentValue`（可能要跑一次登录 shell，最长 5 秒，表单状态显示「正在读取环境变量…」），取不到就报 6.4 的错误，不发请求。
- anthropic 请求**永远不发 `temperature`**（这个 API 版本下发了会返回 400）。
- 不发 `thinking` 参数，用模型默认值。

### 6.3 解析 SSE

**openai**：

- 只看以 `data:` 开头的行，去掉前缀和一个空格；`[DONE]` 表示结束。
- 每行 JSON 取 `choices[0].delta.content`（字符串才要，`null` 跳过）。`delta.reasoning_content`（DeepSeek、通义等推理模型的思考过程）**不输出**，收到时表单状态显示「模型思考中…」。
- `choices[0].finish_reason == "length"` → 标记「被截断」。
- 流里出现 `{"error": {...}}` → 当成错误抛出。

**anthropic**：

- 看 `data:` 行 JSON 的 `type`：
  - `content_block_delta` 且 `delta.type == "text_delta"` → 输出 `delta.text`；其他 delta（`thinking_delta` 等）不输出，收到时显示「模型思考中…」。
  - `message_delta` → 读 `delta.stop_reason`：`max_tokens` 标记「被截断」；`refusal` 当成错误「模型拒绝处理这段内容」。
  - `error` → 读 `error.message` 抛出。
  - 其他类型（`ping`、`message_start` 等）忽略。

两种协议都要容忍：空行、`:` 开头的注释行、`event:` 行、未知字段。一行 JSON 解析失败时跳过这一行，不中断。

对外接口建议：

```swift
struct AIRequest: Sendable { var system: String; var user: String }
enum AIEvent: Sendable { case text(String); case thinking; case truncated }
struct AIClient: Sendable {
    init(session: URLSession = .shared)
    func stream(_ request: AIRequest, provider: AIProvider) -> AsyncThrowingStream<AIEvent, any Error>
}
```

`URLSession` 通过初始化参数注入，测试里换成用自定义 `URLProtocol` 的 session。

### 6.4 错误提示

统一转成一句中文 + 服务端原文（截断到 300 字符）：

| 情况 | 提示 |
| --- | --- |
| 401 / 403 | API Key 无效或没有权限（服务端原文） |
| 404 | 地址或模型名不对（服务端原文） |
| 429 | 请求太频繁或额度不足，请稍后再试（服务端原文） |
| 其他 4xx / 5xx | 服务返回错误 {状态码}（服务端原文） |
| 超时 | 等待超时（{n} 秒），可以调大配置里的 timeout |
| 连不上 | 连不上 {主机}（系统错误描述） |
| 模型拒绝 | 模型拒绝处理这段内容 |
| 流正常结束但没有任何文字 | 模型没有返回内容 |
| `env:` 变量取不到 | 没有找到环境变量 {变量名}。请确认它已在 shell 配置里 export，或者直接把 Key 写进配置文件 |

服务端原文从响应体 JSON 的 `error.message` 取，取不到就用响应体文本。显示前把其中出现的 API Key 原文替换成 `***`（有的中转会把 Key 回显在错误里）。

## 7. 写回编辑器与安全保护

验收会重点测：

1. **开始前记下**：当前 `DocumentSession`（对象身份）、处理范围 `NSRange`、范围内原文。切换「选中部分 / 全文」时重新记。
2. **表单开着时**：仿照现有 `comparing` 机制，`DocumentViewController` 记一个 `rewriting`。期间不换文档（`open(_:)` 里同 `comparing` 一样 beep 并返回 false）；自动保存照常。外部文件变化仍会走 `filesDidChange`，所以第 3 步必须再核对。
3. **点「替换」时**：核对 session 还是那一份、范围没越界、范围内文字和开始时完全一样。任何一项不满足：不替换，提示「文档在生成期间被修改了，结果没有写入。可以拷贝结果后手动处理。」
4. **替换方式**：`textView.shouldChangeText(in:replacementString:)` → `textStorage.replaceCharacters` → `didChangeText()`，同 `MarkdownFormat.swift:288`。这样一次 `⌘Z` 撤销整个修改（`undoManager.setActionName("AI 改写")`），并照常触发 `textDidChange`：标记已修改、刷新预览、草稿自动保存。
5. 替换后选中新内容（处理选区时）或光标放回开头（处理全文时），并滚动到可见。
6. 编辑器不可编辑（还没打开文件）时不能开始。阅读模式可以（只能处理全文），替换后留在阅读模式。

## 8. 隐私

- 文档内容只在用户点「开始」、点快捷方向时发出，不做任何后台请求。
- 表单上始终显示目标主机名。
- Key 只在配置文件里，脱敏规则见配置方案第 5 节和本文 6.4。

## 9. 测试

全部放 `Tests/SilkTests/`，**不访问真实网络、不碰真实配置文件**，网络用自定义 `URLProtocol` 拦截。

`AIConfigTests.swift`（可并入 `SilkConfigTests`）

- 2.3 每条校验规则；anthropic 写 temperature 记问题。
- `default-config.toml` 里的内置方向和风格都能载入，数量和顺序正确。
- 同名覆盖只改 `prompt`、`enabled = false` 隐藏、`builtin-styles = false`。

`AIClientTests.swift`

- URL 规范化（6.1 每条规则各一例，含拒绝 `http://example.com`）。
- 请求头和请求体：openai 带 Bearer、无 Key 不带；anthropic 带 `x-api-key` 和 `anthropic-version`、不带 `temperature`；openai 未配置温度时请求体里没有 `temperature` 键。
- SSE：一个事件被拆在两次网络数据里；注释行和空行；`[DONE]`；`reasoning_content` 不进结果但产生 `.thinking`；`finish_reason: length` 与 `stop_reason: max_tokens` 产生 `.truncated`；`refusal`；流中 `error`；非 2xx 时错误含服务端 `error.message`；服务端回显 Key 时被替换成 `***`。
- 取消：中途取消 Task 后流结束，不再产出。
- `env:` Key：注入假的 `EnvironmentValue`，取到值时请求头里是取到的值；取不到时不发请求并报错。

`AIPromptTests.swift`

- 方向 / 风格 / 补充要求 / 选区说明的各种组合（含只有补充要求、没有方向）。
- front matter 拆分与拼回（YAML、TOML、没有文件头、文件头没闭合时当正文）。
- 去围栏（```markdown、```md、无语言、中间有别的代码块时不误删、没包裹时不动）；末尾换行规则。
- 「存为方向」生成的 TOML：追加到一份配置后能被解析出同名方向且 `prompt` 一致；内容含 `'''`、`"""`、反斜杠时也正确。

`AIRewriteTests.swift`（参照 `DocumentViewControllerTests`）

- 替换选区后文字正确、文档变为已修改、一次撤销恢复原文。
- 生成期间文档被改（模拟外部 reload）后替换被拒绝，原文不变。
- 表单开着时 `open(_:)` 另一个文件返回 false。
- 结果被截断时不能替换。
- 方向的 `keybind` 套到「AI」菜单项上；与 `⌃⌘A` 冲突的方向没有快捷键、仍然显示。

现有测试必须全部继续通过。

## 10. 实施顺序

在配置方案完成之后，分 3 次提交，每次都能编译、测试通过：

1. **核心层**：AI 配置类型和校验、`default-config.toml` 的 AI 段、`AIClient`、`AIPrompt` + 测试 + `Info.plist`。
2. **表单与菜单**：「AI」菜单和右键子菜单（含快捷方向）、`AIRewriteSheet`、流式显示、差异视图、存为方向、写回与保护 + `AIRewriteTests`。
3. **文档与调试钩子**：README；`DebugHooks` 加 `{"action": "aiRewrite", "direction": "润色", "style": "公众号"}`，只打开表单并选好，不自动发请求，方便验收截图。

提交信息沿用仓库格式（`✨feat: …`），用中文。

## 11. 验收清单

- [ ] `swift build` 无新增警告，`swift test` 全部通过，`scripts/build-app.sh` 能打包。
- [ ] 配置里没有模型时，点任一方向：表单提示去配置；在配置文件里加一个模型并保存，表单不关就自动可用。
- [ ] 选中一段，右键「AI 改写 → 润色」：立刻开始，只改这一段，前后文一个字不动。
- [ ] 不选中，`⌃⌘A` 整篇「整理排版」+ 风格「正式汇报」：流式显示、差异正确、替换后 `⌘Z` 一次恢复，事实数字不变。
- [ ] 有 YAML 文件头的文档整篇处理，文件头原样保留。
- [ ] 补充要求写一句话，点「存为方向…」：按钮组里马上出现；配置文件原内容一字不变，末尾多了一段 `[[ai.action]]`。
- [ ] 配置里新加一个 `[[ai.style]]`，保存后再打开表单出现在风格里；给「小红书」写 `enabled = false` 后消失。
- [ ] 用 openai 协议（任一真实服务或本机 Ollama）和 anthropic 协议各跑通一次。
- [ ] Key 写成 `env:DEEPSEEK_API_KEY`、变量只在 `~/.zshrc` 里 export：从程序坞打开 Silk 也能用；把变量名写错时报「没有找到环境变量」。
- [ ] 给一个自定义方向写 `keybind = "ctrl+opt+9"`：菜单上显示且按键可用；写成 `ctrl+cmd+a` 时报冲突，方向仍在菜单里。
- [ ] Key 错误、模型名错误、断网、超时，各自给出 6.4 的提示，提示中没有 Key。
- [ ] 生成中点「停止」/「取消」立即停止，不写入任何内容。
- [ ] 生成中从 Finder 打开同文件夹其他文件，不会切换文档；生成中外部修改了文件，替换被拒绝并提示。
- [ ] 输出被截断时不能替换。
- [ ] 深色模式下表单显示正常。
