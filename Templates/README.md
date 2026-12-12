# Silk 图片模板库

在「文件 → 导出 → 图片…」中选模板，滚动查看全文，存成 PNG、JPEG 或直接拷贝。下面的缩略图来自 Silk 实际导出，周报数字仅用于展示排版。

| [专业汇报](../Resources/Config/default-config.toml) | [新途径·汇报](../Resources/Config/default-config.toml) |
| --- | --- |
| [![专业汇报预览](Previews/report.png)](Previews/report.png) | [![新途径·汇报预览](Previews/xintujing-report.png)](Previews/xintujing-report.png) |
| 白底、墨色标题和钢蓝小标题 | 企业蓝 `#0054FF`，页尾[小新指引贴纸](../Resources/Config/xiaoxin-guide.png)，无 Logo |

| [新途径·卡片](../Resources/Config/default-config.toml) | [新途径·通知](../Resources/Config/default-config.toml) |
| --- | --- |
| [![新途径·卡片预览](Previews/xintujing-card.png)](Previews/xintujing-card.png) | [![新途径·通知预览](Previews/xintujing-notice.png)](Previews/xintujing-notice.png) |
| 浅蓝渐变卡片，页尾[小新抱心贴纸](../Resources/Config/xiaoxin-heart.png)，无 Logo | 顶部企业蓝色带，右上角[小新跳跃贴纸](../Resources/Config/xiaoxin-jump.png)，无 Logo |

| [雾蓝](../Resources/Config/default-config.toml) | [暖笺](../Resources/Config/default-config.toml) | [素白](../Resources/Config/default-config.toml) |
| --- | --- | --- |
| [![雾蓝预览](Previews/mist.png)](Previews/mist.png) | [![暖笺预览](Previews/paper.png)](Previews/paper.png) | [![素白预览](Previews/plain.png)](Previews/plain.png) |

## 添加、修改和移除模板

在「文件 → 导出 → 图片…」中选择「模板库 → 拷贝当前模板配置」，再选「打开配置文件」。把拷贝的段落粘贴到文件末尾，改名后保存。重新打开导出表单，或点「模板库 → 重新载入配置」查看效果。有问题时「模板库」旁会出现 ⚠。

每个模板从 `[[image-template]]` 开始，至少写一个 `name`。内置模板按默认配置顺序排列。用同名段落覆盖个别字段，位置不变，删掉覆盖即可恢复。新名字按书写顺序追加，重复名字只认第一项。设 `enabled = false` 隐藏一项，或在 `[image-export]` 下设 `builtin-templates = false` 只用自己的模板。

```toml
[[image-template]]
name = "部门周报"
layout = "report"
font-size = 18
line-height = 1.72
padding = 48
heading-color = "#182F37"
accent-color = "#15675C"
fill-color = "#ECF6F3"
```

| 字段 | 可选值或含义 |
| --- | --- |
| `name` | 菜单显示名称，同时用来识别同一模板 |
| `enabled` | 默认 `true`，设为 `false` 时隐藏 |
| `layout` | `plain` 素白、`card` 卡片、`report` 汇报 |
| `decoration` | `none` 无、`mist` 丝带、`hills` 远山、`band` 顶部强调色色带（文档以一级标题开头时，标题直接写在色带里） |
| `font` | 标题和引用的字体，`sans` 无衬线、`serif` 衬线 |
| `font-size` | 正文字号 14–24 px，默认 19 |
| `line-height` | 行高倍数 1.4–2.2，默认 1.78 |
| `padding` | 正文左右内边距 24–80 px，默认 52 |
| 颜色 | 值用 `#RRGGBB`。正文 `text-color`、次要文字 `secondary-color`、标题 `heading-color`、强调色 `accent-color`、链接 `link-color`、分隔线 `line-color`、底纹 `fill-color`、高亮 `highlight-color`、纸面 `paper-color`、卡片渐变 `frame-start-color` / `frame-middle-color` / `frame-end-color` |
| `sticker` | 右下方独占一行的 PNG 贴纸，空字符串可移除内置贴纸 |
| `header-sticker` | 右上角贴纸，正文整体下移；搭配 `band` 时立在色带下沿，有一级标题时和标题并排 |

贴纸可写绝对路径、以 `~/` 开头的路径，或相对于**写这行配置的文件**的路径。每张 PNG 最大 16 MiB，须为普通文件。拷贝到剪贴板时使用绝对路径，分享给他人时请一起提供贴纸并调整路径。

## 把模板放在单独的文件里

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

内置项按字段覆盖，新增项按出现顺序追加。主文件优先，引用文件按数组顺序深度优先展开。保管好含有 Key 的文件，分享时只需提供模板和它引用的图片。更多规则见[配置](../README.md#配置)。

## 随应用分发

内置模板和贴纸在 [Resources/Config](../Resources/Config/)，打包时一起复制。预览图保留在本目录的 `Previews/` 中。模板不执行脚本，也不接受任意 HTML 或 CSS。新途径模板使用的小新都是基于标准形象制作的衍生贴纸。
