// 把渲染好的 Markdown HTML 提取成 Word 导出用的中间模型。
// 这里只做结构还原，真正的 OOXML 由 Swift 侧生成；不依赖样式表。

const HLJS = {
  comment: ['#6E7781', { i: true }], quote: ['#6E7781', { i: true }], keyword: ['#CF222E'], 'selector-tag': ['#CF222E'], type: ['#CF222E'], 'template-tag': ['#CF222E'],
  string: ['#0A3069'], regexp: ['#0A3069'], 'meta string': ['#0A3069'],
  number: ['#0550AE'], literal: ['#0550AE'], 'variable constant_': ['#0550AE'], attr: ['#0550AE'], attribute: ['#0550AE'], symbol: ['#0550AE'], operator: ['#0550AE'],
  title: ['#8250DF'], 'title function_': ['#8250DF'], section: ['#8250DF'],
  'title class_': ['#953800'], built_in: ['#953800'], 'selector-class': ['#953800'], 'selector-id': ['#953800'],
  name: ['#116329'], tag: ['#116329'], 'selector-pseudo': ['#116329'],
  meta: ['#57606A'], emphasis: ['#1F2328', { i: true }], strong: ['#1F2328', { b: true }],
  addition: ['#116329', { bg: '#DAFBE1' }], deletion: ['#82071E', { bg: '#FFEBE9' }],
};
const HLJS_RE = /^hljs-([a-z_-]+)$/;
const CALLOUT_KINDS = ['note', 'tip', 'important', 'warning', 'caution', 'success', 'question', 'example', 'quote'];
const TEXT_BLOCKS = new Set(['div', 'section', 'main', 'article', 'header', 'footer', 'figure', 'figcaption', 'center']);

function tokenStyle(name) {
  const full = name.replace(/_/g, ' ').trim();
  if (HLJS[full]) return HLJS[full];
  const base = full.split(' ')[0];
  if (HLJS[base]) return HLJS[base];
  const parts = full.split(' ');
  for (let n = parts.length - 1; n > 0; n--) { const k = parts.slice(n - 1).join(' '); if (HLJS[k]) return HLJS[k]; }
  return null;
}

export function buildWordModel(html, title) {
  const doc = new DOMParser().parseFromString(`<div id="silk-word-root" class="markdown-body">${html}</div>`, 'text/html');
  const root = doc.getElementById('silk-word-root');
  let mathCount = 0, mermaidCount = 0;

  const esc = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

  function alignOf(el) {
    const v = (el.style?.textAlign || el.getAttribute('align') || '').toLowerCase();
    return v === 'center' || v === 'right' || v === 'justify' ? v : '';
  }

  // HTML 里软换行是 <br> + 一个换行文本节点，文本里的换行只当空格，避免 Word 里断两次。
  const cleanText = (text) => text.replace(/\r\n?|\n/g, ' ');

  function inline(node, st = {}) {
    const out = [];
    for (const child of node.childNodes) {
      if (child.nodeType === 3) {
        if (!child.data) continue;
        out.push({ t: cleanText(child.data), ...st });
      } else if (child.nodeType === 1) inlineElement(child, st, out);
    }
    return trimRuns(out);
  }

  function inlineElement(el, st, out) {
    const tag = el.tagName.toLowerCase(), cls = el.classList;
    if (tag === 'br') { out.push({ br: true }); return; }
    if (tag === 'svg' || tag === 'button' || tag === 'script' || tag === 'style') return;
    if (tag === 'input') {
      if (el.type === 'checkbox') out.push({ t: el.checked ? '☑' : '☐', ...st });
      return;
    }
    if (tag === 'sup' && cls.contains('footnote-ref')) {
      const href = el.querySelector('a')?.getAttribute('href') || '';
      out.push({ footnote: href.startsWith('#') ? href.slice(1) : href, ...st });
      return;
    }
    if (tag === 'a' && cls.contains('footnote-backref')) return;
    if (tag === 'span' && cls.contains('katex')) {
      out.push({ math: mathCount++, display: false, tex: katexSource(el), ...st });
      return;
    }
    if (tag === 'img') {
      out.push({ img: el.getAttribute('src') || '', alt: el.getAttribute('alt') || '', title: el.getAttribute('title') || '', ...st });
      return;
    }
    if (tag === 'strong' || tag === 'b') return inlineInto(el, { ...st, b: true }, out);
    if (tag === 'em' || tag === 'i') return inlineInto(el, { ...st, i: true }, out);
    if (tag === 'del' || tag === 's' || tag === 'strike') return inlineInto(el, { ...st, s: true }, out);
    if (tag === 'u' || tag === 'ins') return inlineInto(el, { ...st, u: true }, out);
    if (tag === 'mark') return inlineInto(el, { ...st, mark: true }, out);
    if (tag === 'code' || tag === 'kbd' || tag === 'samp') return inlineInto(el, { ...st, code: true }, out);
    if (tag === 'sup') return inlineInto(el, { ...st, sup: true }, out);
    if (tag === 'sub') return inlineInto(el, { ...st, sub: true }, out);
    if (tag === 'a') {
      const href = el.getAttribute('href') || '';
      return inlineInto(el, { ...st, link: href }, out);
    }
    if (tag === 'span' && cls.contains('katex-display')) {
      out.push({ math: mathCount++, display: true, tex: katexSource(el), ...st });
      return;
    }
    if (tag === 'span' && cls.contains('chip')) return inlineInto(el, { ...st, chip: true }, out);
    if (tag === 'label' || tag === 'span' || tag === 'abbr' || tag === 'small' || tag === 'cite' || tag === 'q' || tag === 'var' || tag === 'time' || tag === 'bdi' || tag === 'bdo') {
      return inlineInto(el, st, out);
    }
    if (TEXT_BLOCKS.has(tag) || tag === 'p' || tag === 'details') {
      // 块级元素出现在行内位置（少见）：按行内文字保留。
      const blocks = blocksFrom(el);
      for (const b of blocks) {
        if (b.k === 'p') out.push(...b.runs);
        else if (b.k === 'code') out.push({ t: b.runs.map((r) => r.t ?? '').join(''), code: true });
      }
      return;
    }
    return inlineInto(el, st, out);
  }

  function inlineInto(el, st, out) {
    if (el.tagName === 'A' && el.classList.contains('wikilink')) {
      // 双链按普通链接处理，后面的文字照常遍历。
    }
    for (const child of el.childNodes) {
      if (child.nodeType === 3) { if (child.data) out.push({ t: cleanText(child.data), ...st }); }
      else if (child.nodeType === 1) inlineElement(child, st, out);
    }
  }

  function trimRuns(runs) {
    while (runs.length && runs[0].br) runs.shift();
    while (runs.length && runs.at(-1).br) runs.pop();
    while (runs.length && !runs[0].br && !runs[0].math && !runs[0].img && typeof runs[0].t === 'string') {
      const trimmed = runs[0].t.replace(/^\s+/, '');
      if (trimmed) { runs[0] = { ...runs[0], t: trimmed }; break; }
      runs.shift();
    }
    while (runs.length && !runs.at(-1).br && !runs.at(-1).math && !runs.at(-1).img && typeof runs.at(-1).t === 'string') {
      const trimmed = runs.at(-1).t.replace(/\s+$/, '');
      if (trimmed) { runs[runs.length - 1] = { ...runs[runs.length - 1], t: trimmed }; break; }
      runs.pop();
    }
    return runs;
  }

  function katexSource(el) { return el.closest?.('.katex-display')?.getAttribute('data-tex') || el.getAttribute('data-tex') || ''; }

  function blocksFrom(parent) {
    const out = [];
    for (const child of parent.childNodes) {
      if (child.nodeType === 3) {
        if (child.data.trim()) out.push({ k: 'p', runs: [{ t: child.data.trim() }] });
      } else if (child.nodeType === 1) {
        const b = blockFor(child);
        if (Array.isArray(b)) out.push(...b); else if (b) out.push(b);
      }
    }
    return out;
  }

  function blockFor(el) {
    const tag = el.tagName.toLowerCase(), cls = el.classList;
    if (tag === 'input') return null;
    if (/^h[1-6]$/.test(tag)) return { k: 'h', level: Number(tag[1]), runs: inline(el), id: el.id || '' };
    if (tag === 'p') {
      const runs = inline(el);
      return runs.length ? { k: 'p', runs, align: alignOf(el) } : null;
    }
    if (tag === 'ul' || tag === 'ol') return list(el);
    if (tag === 'blockquote') return { k: 'quote', blocks: blocksFrom(el) };
    if ((tag === 'div' || tag === 'details') && cls.contains('callout')) return callout(el);
    if (tag === 'div' && cls.contains('code-block')) return codeBlock(el);
    if (tag === 'pre') return { k: 'code', label: '', runs: codeRuns(el.querySelector('code') || el) };
    if (tag === 'table') return { k: 'table', rows: tableRows(el) };
    if (tag === 'hr') return { k: 'rule' };
    if (tag === 'details') return details(el);
    if (tag === 'img') return { k: 'image', src: el.getAttribute('src') || '', alt: el.getAttribute('alt') || '', title: el.getAttribute('title') || '' };
    if (tag === 'div' && cls.contains('mermaid-block')) return mermaid(el);
    if (tag === 'section' && cls.contains('footnotes')) return { k: 'footnotes', items: footnoteItems(el) };
    if ((tag === 'span' || tag === 'div') && cls.contains('katex-display')) return { k: 'math', display: true, image: mathCount++, tex: katexSource(el) };
    if (tag === 'span' && cls.contains('katex')) return { k: 'p', runs: [{ math: mathCount++, display: false, tex: katexSource(el) }] };
    if (tag === 'div' && cls.contains('math-block')) return { k: 'math', display: true, image: mathCount++, tex: el.textContent || '' };
    if (tag === 'video' || tag === 'audio') {
      const src = el.getAttribute('src') || '';
      return src ? { k: 'image', src, alt: el.getAttribute('title') || src, title: '' } : null;
    }
    if (TEXT_BLOCKS.has(tag) || tag === 'body' || tag === 'html') return blocksFrom(el);
    const runs = inline(el);
    return runs.length ? { k: 'p', runs } : null;
  }

  function list(el) {
    const ordered = el.tagName.toLowerCase() === 'ol';
    const start = Math.max(1, Number(el.getAttribute('start')) || 1);
    const items = [...el.children].filter((c) => c.tagName === 'LI').map((li) => {
      const checkbox = li.querySelector(':scope > input[type="checkbox"]');
      const blocks = blocksFrom(li);
      if (checkbox) {
        const first = blocks[0];
        if (first?.k === 'p' && typeof first.runs[0]?.t === 'string') first.runs[0] = { ...first.runs[0], t: first.runs[0].t.replace(/^\s+/, '') };
      }
      return { blocks, checked: checkbox ? checkbox.checked : null };
    });
    return { k: 'list', ordered, start, items };
  }

  function callout(el) {
    const kind = CALLOUT_KINDS.find((k) => el.classList.contains(`callout-${k}`)) || 'note';
    const titleEl = el.querySelector(':scope > .callout-title');
    const bodyEl = el.querySelector(':scope > .callout-body');
    return { k: 'callout', kind, title: titleEl ? inline(titleEl) : [], blocks: bodyEl ? blocksFrom(bodyEl) : [] };
  }

  function codeBlock(el) {
    const label = el.querySelector('.code-lang')?.textContent.trim() || '';
    const code = el.querySelector('pre code') || el.querySelector('pre');
    return { k: 'code', label, runs: code ? codeRuns(code) : [] };
  }

  function codeRuns(el, st = {}) {
    const out = [];
    for (const child of el.childNodes) {
      if (child.nodeType === 3) { if (child.data) out.push({ t: child.data, ...st }); continue; }
      if (child.nodeType !== 1) continue;
      const tag = child.tagName.toLowerCase();
      if (tag === 'br') { out.push({ br: true, ...st }); continue; }
      let next = st;
      for (const c of child.classList) {
        const m = HLJS_RE.exec(c);
        if (!m) continue;
        const hit = tokenStyle(m[1]);
        if (hit) { next = { ...st, color: hit[0], ...(hit[1] || {}) }; break; }
      }
      out.push(...codeRuns(child, next));
    }
    return out;
  }

  function details(el) {
    const summary = el.querySelector(':scope > summary');
    const blocks = [];
    for (const child of el.childNodes) {
      if (child === summary) continue;
      if (child.nodeType === 3) { if (child.data.trim()) blocks.push({ k: 'p', runs: [{ t: child.data.trim() }] }); }
      else if (child.nodeType === 1) { const b = blockFor(child); if (Array.isArray(b)) blocks.push(...b); else if (b) blocks.push(b); }
    }
    return { k: 'details', summary: summary ? inline(summary) : [], blocks, front: el.classList.contains('front-matter') };
  }

  function tableRows(el) {
    const rows = [];
    for (const tr of el.querySelectorAll('tr')) {
      const cells = [...tr.children].filter((c) => /^(TD|TH)$/i.test(c.tagName)).map((cell) => ({
        header: cell.tagName === 'TH', align: alignOf(cell), blocks: blocksFrom(cell).length ? blocksFrom(cell) : [{ k: 'p', runs: [] }],
      }));
      if (cells.length) rows.push({ cells });
    }
    return rows;
  }

  function footnoteItems(el) {
    const items = [];
    for (const li of el.querySelectorAll('li')) {
      const id = li.id || '';
      for (const a of li.querySelectorAll('a.footnote-backref')) a.remove();
      const blocks = blocksFrom(li);
      items.push({ id, blocks });
    }
    return items;
  }

  function mermaid(el) {
    const svg = el.querySelector('svg');
    const source = el.querySelector('.mermaid-src')?.textContent || el.textContent || '';
    if (!svg) return { k: 'code', label: 'mermaid', runs: codeRuns(el.querySelector('.mermaid-src') || el) };
    return { k: 'mermaid', image: mermaidCount++, source };
  }

  const blocks = blocksFrom(root);
  return { title: title || '', blocks };
}
