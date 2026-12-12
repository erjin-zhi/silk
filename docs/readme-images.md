# README 配图需求

给仓库根目录的 `README.md` 补一组配图。目标是把首屏撑起来，并让「对照编辑 / AI 改写 / 导出模板」三件事一眼能看懂。

图片统一放在 `docs/images/`，文件名按下表，README 里会按这些路径引用。

| 文件名 | 用在哪里 | 尺寸 | 来源 |
| --- | --- | --- | --- |
| `readme-hero-light.png` | README 顶部主视觉（浅色） | 1600 × 560 | 生成图 |
| `readme-hero-dark.png` | README 顶部主视觉（深色） | 1600 × 560 | 生成图 |
| `readme-split.png` | 「功能」下方第一张截图 | 2400 × 1500 | 应用真实截图 |
| `readme-ai.png` | 「AI 改写」小节 | 2400 × 1500 | 应用真实截图 |
| `readme-export.png` | 「导出图片」小节 | 2400 × 1500 | 应用真实截图 |
| `readme-templates.png` | 「导出图片」小节，模板一览 | 2160 × 760 | 用现有预览图拼合 |

## 通用要求

- 除主视觉外，**界面截图必须是应用真实运行后截下来的**，不要用 AI 生成、手绘或拼贴冒充界面。截图里不能出现真实姓名、邮箱、客户名、API Key、私人文件路径。
- 截图统一用浅色外观、中文界面、`fixtures/showcase.md` 的内容，窗口圆角和系统阴影保留，背景透明或纯 `#F7F8FA`。
- PNG，sRGB，2 倍像素密度（窗口逻辑尺寸 1200 × 750）。
- 主视觉里不要出现小新、新途径 Logo 或企业蓝 `#0054FF`；Silk 是独立产品，只沿用应用自己的雾蓝配色。
- 生成图不要出现文字、字母、数字、Logo、水印。需要文字时另做图层，避免模型把字写错。

## 1. 主视觉（生成图）

两张只有明暗差异，构图完全一致，方便 README 用 `<picture>` 按系统主题切换。

**浅色 `readme-hero-light.png`**

> 为一款名为 Silk 的 macOS Markdown 编辑器做 1600×560 的横版主视觉。画面主体是一条从左下向右上流动的丝绸缎带，褶皱柔和、边缘干净，有轻微的体积感和高光，像被风吹起的一瞬间。配色从暖白过渡到雾蓝灰（#DCE6F2），阴影用低饱和的蓝灰（#477A92）。背景是极浅的暖灰白 #F7F8FA，带非常克制的纸张纹理。整体安静、克制、有质感，左侧留出约 45% 的空白放标题。不要文字、字母、数字、Logo、水印、UI 元素、人物或吉祥物。不要霓虹、赛博、3D 卡通或过度装饰。

**深色 `readme-hero-dark.png`**

> 同样构图和同样的缎带位置，改为深色版本：背景 #14161A，缎带用低饱和的蓝灰（#5B7F96）到暖灰（#8A8F98），高光柔和，整体对比度降低，适合深色 README。其余要求与浅色版完全一致，不要文字、Logo、人物或 UI。

验收：两张叠在一起时，缎带的起止位置和主要褶皱能对上；缩到 800 px 宽仍然清楚；没有明显的 AI 纹理或重复图案。

## 2. 对照模式截图 `readme-split.png`

真实启动应用，打开 `fixtures/showcase.md`，切到对照模式，侧栏展开，窗口逻辑尺寸 1200 × 750，浅色外观。

```bash
scripts/build-app.sh release
SILK_DEBUG=1 SILK_PROFILE=dev build.nosync/Silk.app/Contents/MacOS/Silk fixtures/showcase.md
swift scripts/debug.swift action=snapshot path=docs/images/readme-split.png
```

验收：左侧源码、右侧预览，滚动位置大致对齐；侧栏能看到文件列表；没有调试窗口、通知、菜单栏隐私信息；文字清楚可读，不要为了好看缩小到看不清。

## 3. AI 改写截图 `readme-ai.png`

在同一篇文档里选中一段中文，打开 AI 改写小窗，输入要求「润色一下，口语化一点」，保留小窗顶部的选区引用和「发送到」主机名。不要真的发送请求，也不要在截图里出现 Key。

```bash
swift scripts/debug.swift action=select text=第二段开头
swift scripts/debug.swift action=aiRewrite instruction=润色一下，口语化一点 glowAt=0.12
swift scripts/debug.swift action=windowSnapshot which=panel path=docs/images/readme-ai.png
```

验收：小窗完整，选区文字和小窗有明确指向关系；输入框里能看到要求；没有真实 API Key、账号或内网地址。

## 4. 导出模板截图 `readme-export.png`

打开图片导出表单，选「专业汇报」模板，让右侧预览显示一篇完整文档，窗口逻辑尺寸 1200 × 750。

```bash
swift scripts/debug.swift action=export format=png template=专业汇报 path=/tmp/silk-export-preview.png
# 再用 windowSnapshot 截表单本身；具体 which 值以 DebugHooks 当前实现为准
swift scripts/debug.swift action=windowSnapshot which=sheet path=docs/images/readme-export.png
```

验收：左侧模板列表、右侧长图预览都清楚；预览里能看出标题、正文和页尾位置；不要截到保存面板或系统弹窗。

## 5. 模板一览 `readme-templates.png`

不要重新生成模板图，直接用仓库里已经验收过的预览图拼合：

- `Templates/Previews/xintujing-report.png`
- `Templates/Previews/xintujing-card.png`
- `Templates/Previews/xintujing-notice.png`

三张等宽横排，间距 40 px，圆角 18 px，浅色背景 `#F7F8FA`，整体 2160 × 760，底部留 40 px。可以加极简的名称标签（新途径·汇报 / 新途径·卡片 / 新途径·通知），字体用系统中文黑体，字号 28 px，颜色 `#1F2F4A`。不要拉伸变形，不要改模板本身的配色和贴纸。

验收：三张预览的宽度一致，贴纸完整，没有被裁切；标签不压住内容。

## 交付

- 六张图按上表命名，放进 `docs/images/`。
- 同时保留生成主视觉时的原始尺寸文件（如果模型只出 1024 宽，先放大到 1600 再交付，不要反向缩小）。
- 交付前逐张检查：没有错字、没有假界面、没有密钥和个人信息。
