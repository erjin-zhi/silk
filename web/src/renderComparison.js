import { renderBlocks, resetBlocks } from './markdown.js';
import { compareBlocks, changedRanges } from './comparison.js';

const el = (tag, cls, text) => Object.assign(document.createElement(tag), cls ? { className: cls } : {}, text ? { textContent: text } : {});
const goTo = (row) => window.scrollTo(0, row ? Math.max(0, window.scrollY + row.getBoundingClientRect().top - 72) : 0);

function cell(block, side) {
  const node = el('div', 'comparison-cell ' + side);
  if (!block) return node;
  const body = el('div', 'blk'), tpl = document.createElement('template');
  tpl.innerHTML = block.html;
  for (const t of tpl.content.querySelectorAll('style, link, base, meta, script, iframe, object')) t.remove();
  body.append(tpl.content); node.append(body);
  return node;
}

function mark(node, spans) {
  const walker = document.createTreeWalker(node, NodeFilter.SHOW_TEXT), ranges = [];
  let offset = 0, idx = 0;
  for (let text; (text = walker.nextNode()) && idx < spans.length; ) {
    const next = offset + text.length;
    while (idx < spans.length && spans[idx][0] < next) {
      const [s, e] = spans[idx], from = Math.max(0, s - offset), to = Math.min(text.length, e - offset);
      if (text.data.slice(from, to).trim()) { const r = document.createRange(); r.setStart(text, from); r.setEnd(text, to); ranges.push(r); }
      if (e > next) break; idx++;
    }
    offset = next;
  }
  for (const r of ranges.reverse()) r.surroundContents(el('span', 'comparison-word'));
}

export function renderComparison(root, before, after, titles, single) {
  const parse = (t) => (resetBlocks(), renderBlocks(t).blocks);
  const rows = compareBlocks(parse(before ?? ''), parse(after)), changes = [], frag = document.createDocumentFragment();
  for (const { before: b, after: a, changed } of rows) {
    const row = el('div', changed ? 'comparison-row comparison-change' : 'comparison-row');
    const left = cell(b, 'comparison-before'), right = cell(a, 'comparison-after');
    if (changed) {
      changes.push(row);
      if (b && a && !left.querySelector('.katex, .mermaid-block, pre') && !right.querySelector('.katex, .mermaid-block, pre')) {
        const r = changedRanges(left.textContent, right.textContent); mark(left, r.before); mark(right, r.after);
      }
    }
    row.append(left, right); frag.append(row);
  }
  if (!rows.length) frag.append(el('div', 'comparison-empty', '空文档'));
  const head = el('header', 'comparison-header'), nav = el('div', 'comparison-nav'), afterH = el('div', 'comparison-after', titles[1]);
  afterH.append(nav); head.append(el('div', 'comparison-before', titles[0]), afterH);
  if (!changes.length) nav.textContent = '排版结果相同';
  else {
    nav.append(el('span', '', changes.length + ' 处变化'));
    if (changes.length > 1) {
      let active = 0;
      for (const step of [-1, 1]) {
        const btn = el('button', '', step < 0 ? '↑' : '↓');
        btn.title = step < 0 ? '上一处变化' : '下一处变化'; btn.setAttribute('aria-label', btn.title);
        btn.onclick = () => goTo(changes[(active = (active + step + changes.length) % changes.length)]);
        nav.append(btn);
      }
    }
  }
  root.className = 'markdown-body comparison';
  root.classList.toggle('long-comparison', rows.length > 400);
  root.classList.toggle('result-only', single);
  root.replaceChildren(head, frag); goTo(changes[0]);
}

export function setResultOnly(root, single) {
  const anchor = document.elementFromPoint(window.innerWidth * 0.6, 70)?.closest('.comparison-row');
  root.classList.toggle('result-only', single);
  if (anchor?.offsetHeight) goTo(anchor);
}
