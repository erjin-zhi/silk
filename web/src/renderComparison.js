import { renderBlocks, resetBlocks } from './markdown.js';
import { compareBlocks, changedRanges, foldRows } from './comparison.js';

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

function buildRow({ before: b, after: a, changed }) {
  const row = el('div', changed ? 'comparison-row comparison-change' : 'comparison-row');
  const left = cell(b, 'comparison-before'), right = cell(a, 'comparison-after');
  if (changed && b && a && !left.querySelector('.katex, .mermaid-block') && !right.querySelector('.katex, .mermaid-block')) {
    const r = changedRanges(left.textContent, right.textContent); mark(left, r.before); mark(right, r.after);
  }
  row.append(left, right); return row;
}

// 折起来的未改动段落：点一下就地展开。
function gapRow(hidden) {
  const row = el('div', 'comparison-gap'), btn = el('button', '', `⋯ ${hidden.length} 段未改动，点击展开`);
  btn.onclick = () => row.replaceWith(...hidden.map(buildRow));
  row.append(btn); return row;
}

/** context 为数字时只显示改动和前后各 context 段，其余折叠。 */
export function renderComparison(root, before, after, titles, single, context = null) {
  const parse = (t) => (resetBlocks(), renderBlocks(t).blocks);
  const rows = compareBlocks(parse(before ?? ''), parse(after)), changes = [], frag = document.createDocumentFragment();
  for (const item of foldRows(rows, context)) {
    if (item.hidden) { frag.append(gapRow(item.hidden)); continue; }
    const row = buildRow(item.row); if (item.row.changed) changes.push(row); frag.append(row);
  }
  if (!rows.length) frag.append(el('div', 'comparison-empty', '空文档'));
  const head = el('header', 'comparison-header'), nav = el('div', 'comparison-nav'), afterH = el('div', 'comparison-after', titles[1]);
  afterH.append(nav); head.append(el('div', 'comparison-before', titles[0]), afterH);
  root._showChange = null;
  if (!changes.length) nav.textContent = '排版结果相同';
  else {
    // 「第 1 / 3 处变化」本身可点：跳到下一处；↑↓ 前后切换。
    let active = 0;
    const count = el('button', 'comparison-count'), show = (i) => {
      active = (i + changes.length) % changes.length; count.textContent = changes.length > 1 ? `第 ${active + 1} / ${changes.length} 处变化` : '1 处变化';
      for (const c of changes) c.classList.toggle('comparison-active', c === changes[active]);
      goTo(changes[active]);
    };
    count.title = changes.length > 1 ? '跳到下一处变化' : '跳到变化处'; count.onclick = () => show(changes.length > 1 ? active + 1 : active);
    nav.append(count);
    if (changes.length > 1) {
      for (const step of [-1, 1]) {
        const btn = el('button', '', step < 0 ? '↑' : '↓');
        btn.title = step < 0 ? '上一处变化' : '下一处变化'; btn.setAttribute('aria-label', btn.title);
        btn.onclick = () => show(active + step); nav.append(btn);
      }
    }
    root._showChange = show;
  }
  root.className = 'markdown-body comparison';
  root.classList.toggle('long-comparison', rows.length > 400);
  root.classList.toggle('result-only', single);
  root.replaceChildren(head, frag);
  if (changes.length) { root._showChange(0); requestAnimationFrame(() => root._showChange?.(0)); } else goTo(null);
}

export function setResultOnly(root, single) {
  const anchor = document.elementFromPoint(window.innerWidth * 0.6, 70)?.closest('.comparison-row');
  root.classList.toggle('result-only', single);
  if (anchor?.offsetHeight) goTo(anchor);
}
