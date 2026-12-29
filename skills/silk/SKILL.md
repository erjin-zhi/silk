---
name: silk
description: 在 macOS 上用 Silk CLI 将 Markdown 导出为 PNG 或 JPEG 长图、PDF、Word 或 HTML，选择 Silk 模板、生成预览并检查报表排版。适用于 Silk 导出、宽表溢出、金额断行或标题孤字检查。
---

# 用 Silk 导出 Markdown

在 macOS 登录会话中使用。优先运行 `/Applications/Silk.app/Contents/Resources/bin/silk --version`，自定义安装可改用 PATH 中的 `silk --version`。确认是 Silk 0.4.0 或更新版本。找不到时说明需要[安装或升级 Silk](https://github.com/erjin-zhi/silk/releases/latest)。下文用 `silk` 代表已确认的命令路径。

先明确输入、输出格式和目的地。仅处理可信文稿，资源引用可能读取本地文件或访问网络。保留原稿，避免覆盖已有文件。只要求检查时只报告发现。

## 长图与整页 PDF

用 `silk templates --json` 查询实际可用的 name。尊重指定模板，未指定可省略 --template 使用用户配置。相对图片路径以原稿目录为基准。以下示例在文稿目录执行，预览请写入临时目录。

```sh
silk check "周报.md" --template "专业汇报"
silk preview "周报.md" --template "专业汇报" -o "$TMPDIR/周报预览.png"
silk export "周报.md" --template "专业汇报" -o "周报.png"
```

- 退出码 3 表示排版提示，按[排版复查指南](references/layout.md)定位。1 为运行错误，2 为参数错误。失败时读取 stderr，未完成检查时不要声称通过。
- 预览为 360 像素宽的长图。检查标题、表格和图片，再用同一模板导出。后缀可换 .jpg、.jpeg 或 .pdf。PDF 为单张长页，超过 14400 CSS 像素时可分段或用图形界面导出 A4。
- 只在用户允许调整时修改副本并复测。查看实际输出，核对数字和边缘裁切。交付文件路径、所用模板和仍需确认的问题。无法目检时说明限制。

## Word 与 HTML

用 `silk export "周报.md" -o "周报.docx"` 或将后缀改为 .html。两者不接受 --template，长图检查结果不能代表 Word 或浏览器排版。确认输出可读，重点核对标题、表格与图片。
