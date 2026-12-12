import { renderBlocks, resetBlocks } from './markdown.js';
import { compareBlocks, changedRanges } from './comparison.js';

// 先分别解析全文，再把两边已排好版的块放到同一行。图片加载、段落换行都由网格自动对齐。
function blocks(text) {
  resetBlocks();
  return renderBlocks(text).blocks;
}

function element(tag, name, label) {
  const node = document.createElement(tag);
  node.className = name;
  if (label) node.textContent = label;
  return node;
}

function cell(block, side) {
  const node = element('div', 'comparison-cell ' + side);
  if (!block) return node;
  const body = element('div', 'blk');
  const template = document.createElement('template');
  template.innerHTML = block.html;
  // 两份文档共享页面，原始 HTML 不得重写对比页的样式、基址或跳转目标。
  for (const tag of template.content.querySelectorAll('style, link, base, meta, script, iframe, object')) tag.remove();
  body.append(template.content);
  node.append(body);
  return node;
}

// 不拆开 strong、a 等行内标签，也不改动用户复制到剪贴板的内容。
function mark(node, spans) {
  const walker = document.createTreeWalker(node, NodeFilter.SHOW_TEXT);
  const ranges = [];
  let offset = 0, index = 0;
  for (let text = walker.nextNode(); text && index < spans.length; text = walker.nextNode()) {
    const next = offset + text.length;
    while (index < spans.length && spans[index][0] < next) {
      const [start, end] = spans[index];
      const from = Math.max(0, start - offset), to = Math.min(text.length, end - offset);
      if (text.data.slice(from, to).trim()) {
        const range = document.createRange();
        range.setStart(text, from);
        range.setEnd(text, to);
        ranges.push(range);
      }
      if (end > next) break;
      index++;
    }
    offset = next;
  }
  for (const range of ranges.reverse()) range.surroundContents(element('span', 'comparison-word'));
}

function emphasize(left, right) {
  if (left.querySelector('.katex, .mermaid-block, pre') || right.querySelector('.katex, .mermaid-block, pre')) return;
  const ranges = changedRanges(left.textContent, right.textContent);
  mark(left, ranges.before);
  mark(right, ranges.after);
}

function goTo(row) {
  window.scrollTo(0, row ? Math.max(0, window.scrollY + row.getBoundingClientRect().top - 72) : 0);
}

function header(titles, changes) {
  const head = element('header', 'comparison-header');
  const before = element('div', 'comparison-before', titles[0]);
  const after = element('div', 'comparison-after', titles[1]);
  head.append(before, after);
  const nav = element('div', 'comparison-nav');
  after.append(nav);
  if (!changes.length) {
    nav.textContent = '排版结果相同';
    return head;
  }
  nav.append(element('span', '', changes.length + ' 处变化'));
  if (changes.length > 1) {
    let active = 0;
    for (const step of [-1, 1]) {
      const btn = element('button', '', step < 0 ? '↑' : '↓');
      btn.title = step < 0 ? '上一处变化' : '下一处变化';
      btn.setAttribute('aria-label', btn.title);
      btn.addEventListener('click', () => {
        active = (active + step + changes.length) % changes.length;
        goTo(changes[active]);
      });
      nav.append(btn);
    }
  }
  return head;
}

export function renderComparison(root, before, after, titles, single) {
  const rows = compareBlocks(blocks(before ?? ''), blocks(after));
  const changes = [];
  const content = document.createDocumentFragment();
  for (const { before, after, changed } of rows) {
    const row = element('div', 'comparison-row');
    const left = cell(before, 'comparison-before');
    const right = cell(after, 'comparison-after');
    if (changed) {
      changes.push(row);
      row.classList.add('comparison-change');
      if (before && after) emphasize(left, right);
    }
    row.append(left, right);
    content.append(row);
  }
  if (!rows.length) content.append(element('div', 'comparison-empty', '空文档'));
  root.className = 'markdown-body comparison';
  root.classList.toggle('long-comparison', rows.length > 400);
  root.classList.toggle('result-only', single);
  root.replaceChildren(header(titles, changes), content);
  goTo(changes[0]);
}

export function setResultOnly(root, single) {
  // 切换结果时留在正在核对的段落附近。
  const anchor = document.elementFromPoint(window.innerWidth * 0.6, 70)?.closest('.comparison-row');
  root.classList.toggle('result-only', single);
  if (anchor?.offsetHeight) goTo(anchor);
}
