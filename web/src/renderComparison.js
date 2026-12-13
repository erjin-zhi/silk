import { renderBlocks, resetBlocks } from './markdown.js';
import { compareBlocks, changedPairs, foldRows, originalSnippet } from './comparison.js';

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

// spans: [{ s, e, p }]，按 s 排序。非空区间包成高亮，空区间（这一侧被删掉的位置）插一个小标记。p 是改动序号，悬停时用来找原文。
function mark(node, spans) {
  const walker = document.createTreeWalker(node, NodeFilter.SHOW_TEXT), ops = [];
  // 删除标记只挂在有字的文本上：落在块与块之间的空白里，会凭空多出一行。
  let offset = 0, idx = 0, solid = null;
  const cutAfter = (p) => { if (!solid) return; const r = document.createRange(); r.setStart(solid, solid.data.trimEnd().length); r.collapse(true); ops.push({ r, p, empty: true }); };
  for (let text; (text = walker.nextNode()) && idx < spans.length; ) {
    const next = offset + text.length, blank = !text.data.trim();
    while (idx < spans.length && spans[idx].s < next) {
      const { s, e, p } = spans[idx], from = Math.max(0, s - offset), to = Math.min(text.length, e - offset);
      if (s === e) {
        // 落在空白里，或落在一段文字开头（其实是上一段末尾被删）：挂到前一段有字的末尾；前面没有字就挂在这里。
        const atHere = !blank && (!solid || text.data.slice(0, from).trim());
        if (atHere) { const r = document.createRange(); r.setStart(text, from); r.collapse(true); ops.push({ r, p, empty: true }); }
        else if (solid) cutAfter(p);
      } else if (text.data.slice(from, to).trim()) { const r = document.createRange(); r.setStart(text, from); r.setEnd(text, to); ops.push({ r, p, empty: false }); }
      if (e > next) break; idx++;
    }
    if (!blank) solid = text;
    offset = next;
  }
  for (; idx < spans.length; idx++) if (spans[idx].s === spans[idx].e) cutAfter(spans[idx].p);
  ops.sort((x, y) => x.r.compareBoundaryPoints(Range.START_TO_START, y.r));
  for (const { r, p, empty } of ops.reverse()) {
    const span = el('span', empty ? 'comparison-word comparison-cut' : 'comparison-word'); span.dataset.p = p;
    if (empty) r.insertNode(span); else r.surroundContents(span);
  }
}

function buildRow({ before: b, after: a, changed }) {
  const row = el('div', changed ? 'comparison-row comparison-change' : 'comparison-row');
  const left = cell(b, 'comparison-before'), right = cell(a, 'comparison-after');
  if (changed && b && a && !left.querySelector('.katex, .mermaid-block') && !right.querySelector('.katex, .mermaid-block')) {
    const text = left.textContent, pairs = changedPairs(text, right.textContent);
    row._original = text; row._pairs = pairs;
    mark(left, pairs.flatMap((x, p) => (x.before[1] > x.before[0] ? [{ s: x.before[0], e: x.before[1], p }] : [])));
    mark(right, pairs.flatMap((x, p) => (x.before[1] > x.before[0] || x.after[1] > x.after[0] ? [{ s: x.after[0], e: x.after[1], p }] : [])));
  }
  row.append(left, right);
  // 只看结果时，整段删掉的地方留一个可以悬停看原文的标记。
  if (changed && b && !a) row.append(el('div', 'comparison-removed', '这里删去了一段（悬停看原文）'));
  return row;
}

// 只看结果时，悬停改动处显示原文：改了的字词显示所在句子的原话，段落其余位置显示整段原文。
function installPeek(root) {
  if (root._peek) return;
  const card = el('div', 'comparison-peek'); card.hidden = true; document.body.append(card); root._peek = card;
  let current = null;
  const hide = () => { current = null; card.hidden = true; };
  const show = (target, fill) => {
    if (current === target) return; current = target; card.replaceChildren(); fill(card); card.hidden = false;
    const r = target.getBoundingClientRect(), w = card.offsetWidth, h = card.offsetHeight, gap = 6;
    const x = Math.max(8, Math.min(r.left, window.innerWidth - w - 8));
    const y = r.bottom + gap + h <= window.innerHeight - 4 || r.top - gap - h < 4 ? r.bottom + gap : r.top - gap - h;
    card.style.left = x + 'px'; card.style.top = Math.max(4, y) + 'px';
  };
  root.addEventListener('mouseover', (e) => {
    if (!root.classList.contains('result-only')) return hide();
    const row = e.target.closest('.comparison-change'); if (!row) return hide();
    const word = e.target.closest('.comparison-after .comparison-word');
    if (word && row._pairs) {
      const pair = row._pairs[Number(word.dataset.p)]; if (!pair) return hide();
      return show(word, (c) => {
        const { prefix, removed, suffix } = originalSnippet(row._original, pair.before);
        c.append(el('div', 'peek-title', removed ? '原文' : '原文（这里是新加的）'));
        const body = el('div', 'peek-body'); body.append(prefix, removed ? el('del', '', removed) : el('span', 'peek-caret'), suffix); c.append(body);
      });
    }
    const target = e.target.closest('.comparison-after, .comparison-removed'); if (!target) return hide();
    const original = row.querySelector('.comparison-before > .blk');
    show(target, (c) => {
      c.append(el('div', 'peek-title', original ? '这一段的原文' : '原文没有这一段（新增）'));
      if (original) { const body = el('div', 'peek-body peek-block'); body.append(original.cloneNode(true)); c.append(body); }
    });
  });
  root.addEventListener('mouseleave', hide);
  window.addEventListener('scroll', hide, { passive: true });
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
  installPeek(root); root._peek.hidden = true;
  root.className = 'markdown-body comparison';
  root.classList.toggle('long-comparison', rows.length > 400);
  root.classList.toggle('result-only', single);
  root.classList.toggle('single-doc', before == null || (single && !rows.some((r) => r.before)));
  root.replaceChildren(head, frag);
  if (changes.length) { root._showChange(0); requestAnimationFrame(() => root._showChange?.(0)); } else goTo(null);
}

export function setResultOnly(root, single) {
  const anchor = document.elementFromPoint(window.innerWidth * 0.6, 70)?.closest('.comparison-row');
  root.classList.toggle('result-only', single); if (root._peek) root._peek.hidden = true;
  if (anchor?.offsetHeight) goTo(anchor);
}
