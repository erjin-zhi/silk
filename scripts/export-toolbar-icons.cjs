// 按需更新工具栏素材，日常构建不依赖 Node 或浏览器。使用 Node 22.13+。
// deps="$(mktemp -d)"
// npm install --prefix "$deps" --no-save kubai-icons@0.28.0 playwright-core@1.64.1
// "$deps/node_modules/.bin/playwright-core" install chromium --only-shell
// NODE_PATH="$deps/node_modules" node scripts/export-toolbar-icons.cjs
//
// https://github.com/kubai087/kubai-icons/blob/master/LICENSING.md
// Kubai Icons 的 MIT 许可和版权声明随应用放在 Resources/Licenses/KubaiIcons.txt。
const { readFileSync, writeFileSync, mkdirSync } = require('node:fs')
const { dirname, join } = require('node:path')
const { chromium } = require('playwright-core')

const root = dirname(require.resolve('kubai-icons/package.json'))
const { toSvg } = require(join(root, 'dist/icon.js'))
const motion = readFileSync(join(root, 'dist/line-motion.js'), 'base64')
const output = join(__dirname, '../Resources/ToolbarIcons')
const icons = ['book-open', 'columns-2', 'code', 'history', 'search', 'square-pen', 'sidebar']

async function exportIcons() {
  if (require('kubai-icons/package.json').version !== '0.28.0') throw Error('需要 kubai-icons@0.28.0')
  const license = readFileSync(join(root, 'LICENSE'))
  if (!license.equals(readFileSync(join(__dirname, '../Resources/Licenses/KubaiIcons.txt')))) {
    throw Error('请先同步 Kubai Icons 的 MIT 许可全文')
  }
  mkdirSync(output, { recursive: true })
  const browser = await chromium.launch()
  try {
    const page = await browser.newPage()
    for (const name of icons) {
      const icon = require('kubai-icons/line/icons/' + name).default
      const markup = toSvg(icon, { size: 42, strokeWidth: 1.5, variant: 'outline', color: '#000' })
      const { png, count } = await page.evaluate(async ({ markup, fx, motion }) => {
        const { attach } = await import('data:text/javascript;base64,' + motion)
        document.body.innerHTML = markup
        const svg = document.querySelector('svg')
        const animation = attach(svg, fx)
        const count = Math.ceil(animation.length * 60 / 1000)
        const canvas = document.createElement('canvas')
        canvas.width = 48 * count
        canvas.height = 48
        const context = canvas.getContext('2d')
        // 首帧直接使用静态图。对描线动画来说，at(0) 会把笔画清空。
        for (let i = 0; i < count; i++) {
          if (i) animation.at(i * 1000 / 60)
          const image = new Image()
          image.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(svg.outerHTML)
          await image.decode()
          // 21 pt 图标居中放进 24 pt 模板，保持按钮布局和点击区域不变。
          const inset = (canvas.height - image.naturalWidth) / 2
          context.drawImage(image, i * 48 + inset, inset)
        }
        return { png: canvas.toDataURL().split(',')[1], count }
      }, { markup, fx: icon.line.fx, motion })
      writeFileSync(join(output, name + '.png'), Buffer.from(png, 'base64'))
      console.log(name, count)
    }
  } finally {
    await browser.close()
  }
}

exportIcons()
