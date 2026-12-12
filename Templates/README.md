# Silk 图片模板库

在「文件 → 导出 → 图片…」中选模板，滚动查看全文，存成 PNG、JPEG 或直接拷贝。下面的缩略图来自 Silk 实际导出，周报数字仅用于展示排版。

| [专业汇报](report.json) | [新途径·汇报](xintujing-report.json) |
| --- | --- |
| [![专业汇报预览](Previews/report.png)](Previews/report.png) | [![新途径·汇报预览](Previews/xintujing-report.png)](Previews/xintujing-report.png) |
| 白底、墨色标题和钢蓝小标题 | 企业蓝 `#0054FF`，页尾[小新指引贴纸](xiaoxin-guide.png)，无 Logo |

| [新途径·卡片](xintujing-card.json) | [新途径·通知](xintujing-notice.json) |
| --- | --- |
| [![新途径·卡片预览](Previews/xintujing-card.png)](Previews/xintujing-card.png) | [![新途径·通知预览](Previews/xintujing-notice.png)](Previews/xintujing-notice.png) |
| 浅蓝渐变卡片，页尾[小新抱心贴纸](xiaoxin-heart.png)，无 Logo | 顶部企业蓝色带，右上角[小新跳跃贴纸](xiaoxin-jump.png)，无 Logo |

| [雾蓝](mist.json) | [暖笺](paper.json) | [素白](plain.json) |
| --- | --- | --- |
| [![雾蓝预览](Previews/mist.png)](Previews/mist.png) | [![暖笺预览](Previews/paper.png)](Previews/paper.png) | [![素白预览](Previews/plain.png)](Previews/plain.png) |

## 添加、修改和移除模板

1. 在图片预览中点「模板库 → 打开模板文件夹」。个人目录为 `~/Library/Application Support/Silk/Templates/`。
2. 从 GitHub 下载模板的原始 JSON 文件，放进这个目录。如果有 `sticker` 或 `headerSticker`，把对应 PNG 一起放在同一层。也可以选「复制当前模板」从现有配置开始，Silk 会在 Finder 里选中新副本。
3. 用文本编辑器修改副本，保存后点「模板库 → 重新载入模板」。下次打开图片预览也会自动读取。移除个人模板时，将该 JSON 移出文件夹即可。
4. 每个模板用 `id` 区分。个人模板和内置模板的 `id` 相同时，优先使用个人版本。移走个人版本后会恢复内置模板。同一目录出现重复 `id` 时按文件名排序保留第一份。载入失败的文件会被跳过，点「重新载入模板」可查看详情。

## 配置示例

以下内容可保存为 `weekly.json`。只需提供 `id` 和 `name` 即可创建素白模板。

```json
{
  "id": "weekly",
  "name": "部门周报",
  "layout": "report",
  "fontSize": 18,
  "lineHeight": 1.72,
  "padding": 48,
  "colors": {
    "heading": "#182F37",
    "accent": "#15675C",
    "fill": "#ECF6F3"
  }
}
```

| 字段 | 可选值或含义 |
| --- | --- |
| `id`、`name` | 唯一标识只含英文字母、数字、连字符、下划线。名称显示在模板菜单里 |
| `order` | 整数，越小越靠前，默认 100 |
| `layout` | `plain` 素白、`card` 卡片、`report` 汇报 |
| `decoration` | `none` 无、`mist` 丝带、`hills` 远山、`band` 顶部强调色色带 |
| `font` | 标题和引用的字体，`sans` 无衬线、`serif` 衬线 |
| `fontSize` | 正文字号 14–24 px，默认 19 |
| `lineHeight` | 行高倍数 1.4–2.2，默认 1.78 |
| `padding` | 正文左右内边距 24–80 px，默认 52 |
| `colors` | 颜色值用 `#RRGGBB`。正文 `text`、次要文字 `secondary`、标题 `heading`、强调色 `accent`、链接 `link`、分隔线 `line`、底纹 `fill`、高亮 `highlight`、纸面 `paper`、卡片渐变 `frameStart` / `frameMiddle` / `frameEnd` |
| `sticker` | 同目录的 PNG 文件名，例如 `xiaoxin-guide.png`。贴纸在右下方单独占一行，删除该字段即可隐藏 |
| `headerSticker` | 同目录的 PNG 文件名。贴纸放在页面右上角，正文整体下移让开；和 `band` 搭配时跨在色带下沿 |

## 随应用分发

把新的 JSON 和配套 PNG 加到仓库的 `Templates/` 顶层，再运行 `scripts/build-app.sh`。打包只复制顶层的配置和贴纸，预览图放在 `Previews/` 下。移出顶层的模板不会进入下一次构建。模板配置不执行脚本，也不接受任意 HTML 或 CSS。

模板文件使用 UTF-8 编码，单个 JSON 最大 128 KiB，单张贴纸最大 16 MiB。请使用普通文件，避免符号链接。新途径模板使用的小新都是基于标准形象制作的衍生贴纸。
