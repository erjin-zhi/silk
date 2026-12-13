import { anchorBlockIndex, assignHeadingIds, highlightCode, renderBlocks, renderTex, resetBlocks } from './markdown.js';
import { deps } from './deps.js';
import { sourceSelection } from './selection.js';
import { renderComparison, setResultOnly } from './renderComparison.js';
import { buildWordModel } from './word.js';

const root = document.getElementById('content'), base = document.getElementById('doc-base');
const post = (msg) => window.webkit?.messageHandlers?.silk?.postMessage(msg);
const darkQuery = window.matchMedia('(prefers-color-scheme: dark)');

let current = [], totalLines = 1, text = '', contextTarget = null, pressedSelection = null;
let virtual = false, highlighted = null, layoutEpoch = 0, suppressScrollUntil = 0;
let virtualFrame = 0, scrollFrame = 0, mermaidSeq = 0, mermaidQueue = Promise.resolve();
let katexCssLoaded = false, libsPromise = null, selectionFrame = 0, selectionShown = false, lastRange = null, selecting = false;
const live = new Set(), mermaidCache = new Map(), timings = {}, scripts = new Map();
const VIRTUAL_MIN = 600, NEAR = 1400, FAR = 5000, COPY_BTN = '<button class="copy-btn" type="button">复制</button>';
const NEED_DOM_RE = /<(?:script|iframe|object|embed|details|img|video|source|a)\b|\son[a-z]+\s*=|javascript:|mermaid-block|katex-pending|data-hl=/i;
const ATTR_URL_RE = /^(?:href|src|xlink:href|action|formaction)$/i;

const loadScript = (src, globalName) => scripts.get(src) ?? (() => {
  const p = new Promise((res, rej) => document.head.append(Object.assign(document.createElement('script'), { src, onload: () => res(window[globalName]), onerror: (e) => { scripts.delete(src); rej(e); } })));
  scripts.set(src, p); return p;
})();

function hydrateElement(el) {
  if (deps.katex) for (const n of el.querySelectorAll('.katex-pending')) { const t = document.createElement('span'); t.innerHTML = renderTex(n.textContent, n.dataset.d === '1'); n.replaceWith(...t.childNodes); }
  if (deps.hljs) for (const c of el.querySelectorAll('code[data-hl]')) { c.innerHTML = highlightCode(c.textContent, c.dataset.hl); c.removeAttribute('data-hl'); }
}

function ensurePendingLibs() {
  const jobs = [];
  if (deps.needKatex && !deps.katex) {
    if (!katexCssLoaded) { katexCssLoaded = true; document.head.append(Object.assign(document.createElement('link'), { rel: 'stylesheet', href: 'silk://app/katex/katex.min.css' })); }
    jobs.push(loadScript('silk://app/katex.min.js', 'katex').then((k) => (deps.katex = k)).catch(() => {}));
  }
  if (deps.needHljs && !deps.hljs) jobs.push(loadScript('silk://app/hljs.min.js', 'hljs').then((h) => (deps.hljs = h)).catch(() => {}));
  if (!jobs.length) return Promise.resolve();
  return (libsPromise = Promise.all(jobs).then(() => {
    deps.needKatex = deps.needHljs = false;
    if (root.classList.contains('comparison')) hydrateElement(root); else for (const el of live) hydrateElement(el);
    layoutEpoch++;
  }));
}

function patch(blocks) {
  const old = current, n = blocks.length, o = old.length; let pre = 0, suf = 0;
  while (pre < n && pre < o && old[pre]._html === blocks[pre].html) pre++;
  while (suf < n - pre && suf < o - pre && old[o - 1 - suf]._html === blocks[n - 1 - suf].html) suf++;
  const reusable = new Map();
  for (let i = pre; i < o - suf; i++) { const el = old[i], l = reusable.get(el._html); l ? l.push(el) : reusable.set(el._html, [el]); }
  const next = old.slice(0, pre), anchor = suf > 0 ? old[o - suf] : null, created = [], frag = document.createDocumentFragment();
  for (let i = pre; i < n - suf; i++) {
    const b = blocks[i]; let el = reusable.get(b.html)?.shift();
    if (!el) { el = Object.assign(document.createElement('div'), { className: /^<h[123][ >]/.test(b.html) ? 'blk blk-h' : 'blk', _html: b.html, _htmlIds: b.ids, _live: false }); created.push(el); }
    frag.append(el); next.push(el);
  }
  if (frag.childNodes.length) root.insertBefore(frag, anchor);
  for (const list of reusable.values()) for (const el of list) { el.remove(); live.delete(el); }
  for (let i = o - suf; i < o; i++) next.push(old[i]);
  for (let i = 0; i < n; i++) { const el = next[i]; if (el._l !== blocks[i].start) { el._l = blocks[i].start; el.dataset.l = String(el._l); } el._e = blocks[i].end; el._math = blocks[i].math; }
  current = next; return created;
}

const estimateHeight = (el) => el._h ?? Math.max(24, (el._e - el._l) * 27);
const applyHeadingIds = (el) => { if (!el._ids?.length) return; const hs = el.querySelectorAll('[data-slug]'); for (let i = 0; i < hs.length && i < el._ids.length; i++) if (hs[i].id !== el._ids[i]) hs[i].id = el._ids[i]; };

function materialize(el) {
  if (el._live) return;
  el.style.height = ''; el.innerHTML = el._html; el._live = true; live.add(el);
  if ((deps.katex && el._html.includes('katex-pending')) || (deps.hljs && el._html.includes('data-hl='))) hydrateElement(el);
  if (el._ids?.length) applyHeadingIds(el);
  if (el._html.includes('mermaid-block')) renderMermaid([el]);
  if (el._html.includes('<img')) for (const img of el.querySelectorAll('img')) if (!img.complete) img.addEventListener('load', () => layoutEpoch++, { once: true });
}

function updateVirtual() {
  if (!virtual || !current.length) return;
  const y = window.scrollY, h = window.innerHeight, from = Math.max(0, blockIndexForY(y - NEAR)), to = blockIndexForY(y + h + NEAR), show = [], hide = [];
  for (let k = from; k <= to; k++) if (!current[k]._live) show.push(current[k]);
  for (const el of live) { const r = el.getBoundingClientRect(); if (r.bottom < -FAR || r.top > h + FAR) hide.push([el, r.height]); }
  if (!show.length && !hide.length) return;
  const anchor = current[Math.max(0, blockIndexForY(y))], before = anchor.getBoundingClientRect().top;
  for (const [el, ht] of hide) { el._h = ht; el.style.height = ht + 'px'; el.textContent = ''; el._live = false; live.delete(el); if (highlighted && !highlighted.isConnected) highlighted = null; }
  for (const el of show) materialize(el);
  layoutEpoch++;
  const shift = anchor.getBoundingClientRect().top - before;
  if (Math.abs(shift) > 0.5) { suppressScrollUntil = performance.now() + 50; window.scrollBy(0, shift); }
}

const scheduleVirtual = () => { if (virtual && !virtualFrame) virtualFrame = requestAnimationFrame(() => { virtualFrame = 0; updateVirtual(); }); };
const materializeAll = () => { for (const el of current) materialize(el); layoutEpoch++; };
window.addEventListener('scroll', scheduleVirtual, { passive: true });
window.addEventListener('resize', scheduleVirtual);
window.addEventListener('beforeprint', materializeAll);

function render(source) {
  contextTarget = pressedSelection = null; text = source;
  const t0 = performance.now(), atBottom = window.scrollY > 0 && window.innerHeight + window.scrollY >= document.documentElement.scrollHeight - 2;
  const result = renderBlocks(source), t1 = performance.now(); totalLines = result.totalLines;
  const created = patch(result.blocks), ids = assignHeadingIds(result.blocks), t2 = performance.now();
  for (let k = 0; k < current.length; k++) { const el = current[k], next = ids[k]; if (!el._ids || el._ids.length !== next.length || el._ids.some((id, i) => id !== next[i])) { el._ids = next; if (el._live) applyHeadingIds(el); } }
  layoutEpoch++; root.classList.toggle('empty', !current.length);
  const wasVirtual = virtual; virtual = current.length > VIRTUAL_MIN;
  root.classList.toggle('virtual', virtual);
  if (virtual) {
    if (!live.size) {
      let acc = 0, limit = (window.innerHeight || 700) + 400;
      for (const el of created) { const est = estimateHeight(el); if (window.scrollY === 0 && acc < limit) materialize(el); else el.style.height = est + 'px'; acc += est; }
      window.scrollY > 0 ? updateVirtual() : scheduleVirtual();
    } else {
      const fresh = new Set(created);
      for (let k = 0; k < current.length; k++) {
        if (!fresh.has(current[k])) continue;
        let end = k; while (end + 1 < current.length && fresh.has(current[end + 1])) end++;
        const near = current[k - 1]?._live || current[end + 1]?._live;
        for (let m = k; m <= end; m++) near ? materialize(current[m]) : (current[m].style.height = estimateHeight(current[m]) + 'px');
        k = end;
      }
      scheduleVirtual();
    }
    timings.virtual = performance.now() - t2;
  } else { if (wasVirtual) for (const el of current) materialize(el); for (const el of created) materialize(el); }
  if (atBottom) { window.scrollTo(0, document.documentElement.scrollHeight); updateVirtual(); window.scrollTo(0, document.documentElement.scrollHeight); }
  if (deps.needKatex || deps.needHljs) ensurePendingLibs();
  timings.parse = t1 - t0; timings.patch = t2 - t1; return { ms: performance.now() - t0, blocks: current.length };
}

const initMermaid = (m, theme = darkQuery.matches ? 'dark' : 'default') => m.initialize({ startOnLoad: false, securityLevel: 'strict', theme, fontFamily: '-apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif' });
const loadMermaid = () => loadScript('silk://app/mermaid.min.js', 'mermaid').then((m) => (m._init ? m : ((m._init = true), initMermaid(m), m)));
const mermaidObserver = new IntersectionObserver((entries) => {
  const vis = entries.filter((e) => e.isIntersecting).map((e) => e.target);
  for (const b of vis) mermaidObserver.unobserve(b);
  if (vis.length) mermaidQueue = mermaidQueue.then(() => drawMermaidNow(vis));
}, { rootMargin: '1200px 0px' });

function renderMermaid(elements, force = false) {
  for (const el of elements) for (const b of el.querySelectorAll('.mermaid-block')) { if (!b._svgDone || force) { b._src ??= b.textContent; b._svgDone = false; mermaidObserver.observe(b); } }
}

async function drawMermaidNow(targets) {
  targets = targets.filter((b) => b.isConnected && !b._svgDone); if (!targets.length) return;
  let mermaid; try { mermaid = await loadMermaid(); } catch { return; }
  for (const b of targets) {
    const hit = mermaidCache.get(b._src);
    if (hit) { b.innerHTML = hit; b._svgDone = true; continue; }
    const id = `mmd-${++mermaidSeq}`;
    try { const { svg } = await mermaid.render(id, b._src); b.innerHTML = svg; b.classList.remove('error'); if (mermaidCache.size > 200) mermaidCache.clear(); mermaidCache.set(b._src, svg); }
    catch (e) { document.getElementById('d' + id)?.remove(); b.classList.add('error'); b.innerHTML = '<pre class="mermaid-src"></pre><p class="mermaid-error"></p>'; b.firstChild.textContent = b._src; b.lastChild.textContent = String(e?.message ?? e).split('\n')[0]; }
    b._svgDone = true; await new Promise((r) => setTimeout(r, 0));
  }
  layoutEpoch++;
}
darkQuery.addEventListener('change', () => { const p = scripts.get('silk://app/mermaid.min.js'); if (p) { mermaidCache.clear(); p.then((m) => { initMermaid(m); renderMermaid([root], true); }); } });

const docTop = (el) => el.getBoundingClientRect().top + window.scrollY;
const bsearch = (fn) => { let lo = 0, hi = current.length - 1; if (hi < 0) return -1; while (lo < hi) { const m = (lo + hi + 1) >> 1; fn(current[m]) ? (lo = m) : (hi = m - 1); } return lo; };
const blockIndexForLine = (line) => bsearch((el) => el._l <= line), blockIndexForY = (y) => bsearch((el) => docTop(el) <= y);

function blockAnchors(el) {
  if (el._epoch === layoutEpoch && el._anchors) return el._anchors;
  const list = [{ line: el._l, top: docTop(el), el }];
  for (const sub of el.querySelectorAll('[data-r]')) { const r = Number(sub.dataset.r); if (r <= 0 || sub.offsetParent === null) continue; const a = { line: el._l + r, top: docTop(sub), el: sub }, last = list.at(-1); if (a.line > last.line && a.top >= last.top) list.push(a); }
  return (el._epoch = layoutEpoch, el._anchors = list);
}

function mapCoord(k, val, f, t) {
  if (k < 0) return 0;
  const list = blockAnchors(current[k]); let i = 0; while (i + 1 < list.length && list[i + 1][f] <= val) i++;
  const a = list[i], b = list[i + 1] ?? (current[k + 1] ? { line: current[k + 1]._l, top: docTop(current[k + 1]) } : { line: Math.max(totalLines, current[k]._e), top: document.documentElement.scrollHeight });
  return val <= a[f] || b[f] <= a[f] ? a[t] : a[t] + Math.min(1, (val - a[f]) / (b[f] - a[f])) * (b[t] - a[t]);
}
const lineToY = (line) => mapCoord(blockIndexForLine(line), line, 'line', 'top'), yToLine = (y) => mapCoord(blockIndexForY(y), y, 'top', 'line');

new ResizeObserver(() => layoutEpoch++).observe(root);
root.addEventListener('toggle', () => layoutEpoch++, true);
window.addEventListener('scroll', () => { if (performance.now() < suppressScrollUntil || scrollFrame) return; scrollFrame = requestAnimationFrame(() => { scrollFrame = 0; post({ type: 'scroll', line: yToLine(window.scrollY) }); }); }, { passive: true });

function scrollToLine(line) { suppressScrollUntil = performance.now() + 100; const go = () => window.scrollTo(0, line <= 0 ? 0 : Math.max(0, lineToY(line))); go(); if (virtual && line > 0) { updateVirtual(); go(); updateVirtual(); } }
function scrollToId(id) {
  const find = () => document.getElementById(id) ?? document.querySelector(`a[name="${CSS.escape(id)}"]`); let target = find();
  if (!target && virtual) { const el = current[anchorBlockIndex(current.map((b) => ({ ids: b._htmlIds })), current.map((b) => b._ids), id)]; if (el) { window.scrollTo(0, docTop(el)); updateVirtual(); target = find(); } }
  if (!target) return;
  target.scrollIntoView({ block: 'start' });
  if (virtual) { updateVirtual(); target.scrollIntoView({ block: 'start' }); requestAnimationFrame(() => { updateVirtual(); if (target.isConnected) target.scrollIntoView({ block: 'start' }); }); }
}

function elementForLine(line) {
  const blk = current[blockIndexForLine(line)]; if (!blk || line < blk._l || line >= blk._e) return null;
  let target = blk, best = 0, rel = line - blk._l;
  for (const sub of blk.querySelectorAll('[data-r]')) { const r = Number(sub.dataset.r); if (r > 0 && r <= rel && r >= best && sub.offsetParent !== null) { best = r; target = sub; } }
  return target;
}
function highlightLine(line) { const target = elementForLine(line); if (highlighted !== target) { highlighted?.classList.remove('cursor-block'); target?.classList.add('cursor-block'); highlighted = target; } }
function reveal(line) {
  suppressScrollUntil = performance.now() + 150;
  const go = () => window.scrollTo(0, Math.max(0, lineToY(line) - window.innerHeight / 4)); go(); if (virtual) { updateVirtual(); go(); updateVirtual(); }
  const target = elementForLine(line) ?? current[blockIndexForLine(line)]; if (!target) return;
  target.classList.remove('search-flash'); void target.offsetWidth; target.classList.add('search-flash'); setTimeout(() => target.classList.remove('search-flash'), 1700);
}

async function exportHTML(source) {
  if (typeof source === 'string' && source !== text) render(source);
  if (deps.needKatex || deps.needHljs) await ensurePendingLibs(); else if (libsPromise) await libsPromise;
  const baseHref = base.href, abs = (v) => { try { return new URL(v, baseHref).href; } catch { return v; } }, mermaidSvgs = new Map(), tpl = document.createElement('template');
  if (current.some((el) => el._html.includes('mermaid-block'))) {
    let mermaid = null; try { mermaid = await loadMermaid(); } catch {}
    if (mermaid) {
      const srcs = []; for (const el of current) if (el._html.includes('mermaid-block')) { tpl.innerHTML = el._html; for (const b of tpl.content.querySelectorAll('.mermaid-block')) srcs.push(b.textContent); }
      const unique = [...new Set(srcs)].filter((s) => darkQuery.matches || !mermaidCache.has(s));
      if (!darkQuery.matches) for (const s of srcs) if (mermaidCache.has(s)) mermaidSvgs.set(s, mermaidCache.get(s));
      if (unique.length) {
        const run = mermaidQueue.then(async () => {
          initMermaid(mermaid, 'default');
          try { for (const s of unique) { const id = `mmd-x${++mermaidSeq}`; try { const { svg } = await mermaid.render(id, s); mermaidSvgs.set(s, svg); if (!darkQuery.matches) mermaidCache.set(s, svg); } catch { document.getElementById('d' + id)?.remove(); mermaidSvgs.set(s, null); } } }
          finally { initMermaid(mermaid); }
        });
        mermaidQueue = run.catch(() => {}); await run;
      }
    }
  }
  let title = '', math = false; const parts = new Array(current.length);
  for (let i = 0; i < current.length; i++) {
    const el = current[i]; let html = el._html;
    if (!math && el._math) math = true;
    if (html.includes(COPY_BTN)) html = html.replaceAll(COPY_BTN, '');
    if (el._ids?.length) { let idx = 0; html = html.replace(/\sdata-slug="[^"]*"/g, (m) => idx < el._ids.length ? `${m} id="${el._ids[idx++]}"` : m); }
    if (NEED_DOM_RE.test(html)) {
      tpl.innerHTML = html; const frag = tpl.content; hydrateElement(frag);
      for (const b of frag.querySelectorAll('.mermaid-block')) { const src = b.textContent, svg = mermaidSvgs.get(src); if (svg) { b.innerHTML = svg; b.classList.remove('error'); } else if (mermaidSvgs.has(src)) { b.classList.add('error'); b.innerHTML = '<pre class="mermaid-src"></pre>'; b.firstChild.textContent = src; } }
      for (const n of frag.querySelectorAll('script, iframe, object, embed, .copy-btn')) n.remove();
      for (const n of frag.querySelectorAll('details')) n.open = true;
      for (const n of frag.querySelectorAll('*')) {
        for (const a of [...n.attributes]) if (/^on/i.test(a.name) || (ATTR_URL_RE.test(a.name) && /^\s*javascript:/i.test(a.value))) n.removeAttribute(a.name);
        if ((n.tagName === 'IMG' || n.tagName === 'VIDEO' || n.tagName === 'SOURCE') && n.hasAttribute('src')) n.setAttribute('src', abs(n.getAttribute('src')));
        else if (n.tagName === 'A' && n.hasAttribute('href') && !n.getAttribute('href').startsWith('#')) n.setAttribute('href', abs(n.getAttribute('href')));
      }
      if (!title) title = frag.querySelector('h1')?.textContent.trim() || '';
      html = tpl.innerHTML;
    } else if (!title && html.includes('<h1')) { tpl.innerHTML = html; title = tpl.content.querySelector('h1')?.textContent.trim() || ''; }
    const cls = el.className.replace(/\b(?:cursor-block|search-flash)\b/g, '').trim();
    parts[i] = `<div class="${cls}">${html}</div>`;
  }
  return { html: parts.join(''), title, math };
}

const lineOf = (node) => { const el = node.closest?.('[data-r], .blk'); if (!el) return null; const blk = el.closest('.blk'); return blk._l + (el === blk ? 0 : Number(el.dataset.r)); };
const visibleRects = (r) => [...r.getClientRects()].filter((x) => x.width > 0 && x.height > 0);
// 选区最后一个看得见的字。range.getClientRects() 里混着整块元素的边框，最后一项常常不在末尾那行。
function lastCharRect(range) {
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  let node = range.endContainer, end = range.endOffset;
  if (node.nodeType !== Node.TEXT_NODE) {
    const next = node.childNodes[end]; walker.currentNode = next ?? node;
    node = next ? walker.previousNode() : (walker.lastChild() ?? walker.previousNode()); end = node?.length ?? 0;
  }
  while (node && range.intersectsNode(node)) {
    const start = node === range.startContainer ? range.startOffset : 0, i = node.data.slice(0, end).trimEnd().length;
    if (i > start) {
      const r = document.createRange(), low = /[\uDC00-\uDFFF]/.test(node.data[i - 1]) && i - 2 >= start;
      r.setStart(node, i - (low ? 2 : 1)); r.setEnd(node, i);
      const rect = visibleRects(r).at(-1); if (rect) return rect;
    }
    walker.currentNode = node; node = walker.previousNode(); end = node?.length ?? 0;
  }
  return null;
}
function reportSelection() {
  selectionFrame = 0; const sel = window.getSelection(), range = !selecting && sel && !sel.isCollapsed && sel.rangeCount === 1 ? sel.getRangeAt(0) : null;
  const inside = range && root.contains(range.commonAncestorContainer), end = inside ? lastCharRect(range) ?? visibleRects(range).at(-1) : null;
  if (!end || !sel.toString().trim()) { if (selectionShown) post({ type: 'selection' }); selectionShown = false; lastRange = null; return; }
  selectionShown = true;
  const same = lastRange !== null && range.compareBoundaryPoints(Range.START_TO_START, lastRange) === 0 && range.compareBoundaryPoints(Range.END_TO_END, lastRange) === 0;
  const box = range.getBoundingClientRect();
  lastRange = range.cloneRange(); post({ type: 'selection', x: end.right, y: end.top, height: end.height, left: box.left, top: box.top, right: box.right, bottom: box.bottom, same });
}
const scheduleSelection = () => { if (!selectionFrame) selectionFrame = setTimeout(reportSelection, 16); };

document.addEventListener('mousedown', (e) => { if (e.button === 0) selecting = true; lastRange = null; pressedSelection = (e.button === 2 || (e.button === 0 && e.ctrlKey)) ? sourceSelection(root, text) : null; });
document.addEventListener('mouseup', () => { selecting = false; scheduleSelection(); });
document.addEventListener('selectionchange', scheduleSelection);
window.addEventListener('scroll', () => selectionShown && scheduleSelection(), { passive: true });
window.addEventListener('resize', () => selectionShown && scheduleSelection());
document.addEventListener('contextmenu', (e) => { contextTarget = { line: lineOf(e.target) ?? Math.floor(yToLine(e.pageY)), ...(pressedSelection ?? sourceSelection(root, text)) }; pressedSelection = null; });
document.addEventListener('click', (e) => {
  const link = e.target.closest('a[href]');
  if (link) { e.preventDefault(); const raw = link.getAttribute('href'); raw.startsWith('#') ? scrollToId(decodeURIComponent(raw.slice(1))) : post({ type: 'link', href: link.href, wiki: link.dataset.wiki ?? null }); return; }
  const copy = e.target.closest('.copy-btn');
  if (copy) { post({ type: 'copy', text: copy.closest('.code-block')?.querySelector('code')?.textContent ?? '' }); copy.textContent = '已复制'; setTimeout(() => (copy.textContent = '复制'), 1200); return; }
  if (document.body.dataset.mode !== 'split' || !window.getSelection().isCollapsed || e.target.closest('summary, input')) return;
  const line = lineOf(e.target); if (line !== null) post({ type: 'click', line });
});

window.silk = {
  showComparison(before, after, baseURL, titles, single, context) {
    if (!root.classList.contains('comparison')) document.head.append(Object.assign(document.createElement('meta'), { httpEquiv: 'Content-Security-Policy', content: "img-src silk: silk-file: data: blob:; media-src silk-file:; form-action 'none'" }));
    base.href = baseURL; renderComparison(root, before, after, titles, single, context ?? null); renderMermaid([root]); if (deps.needKatex || deps.needHljs) ensurePendingLibs();
  },
  showResultOnly: (s) => setResultOnly(root, s), contextTarget: (s) => (s === text ? contextTarget : null),
  selectionTarget(s) { if (s !== text) return null; const n = window.getSelection()?.anchorNode, el = n?.nodeType === 1 ? n : n?.parentElement; return { line: (el && lineOf(el)) ?? Math.floor(yToLine(window.scrollY)), ...sourceSelection(root, text) }; },
  setDocument(source, baseURL, line) { base.href = baseURL; root.textContent = ''; current = []; live.clear(); highlighted = null; resetBlocks(); const stats = render(source); if (line) scrollToLine(line); else if (window.scrollY !== 0) window.scrollTo(0, 0); return stats; },
  update: render, edit: (start, removed, inserted) => render(text.slice(0, start) + inserted + text.slice(start + removed)),
  scrollToLine, scrollToId, materializeAll, timings, highlightLine, reveal, exportHTML, topLine: () => yToLine(window.scrollY),
  async wordDocument(source) { const body = await exportHTML(source); return JSON.stringify({ html: body.html, model: buildWordModel(body.html, body.title) }); },
  setMode(mode) { document.body.dataset.mode = mode; if (mode !== 'split') { highlighted?.classList.remove('cursor-block'); highlighted = null; } },
};
post({ type: 'ready' });
