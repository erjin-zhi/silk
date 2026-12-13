const SKIP = '.code-head, .callout-title, .front-matter, .mermaid-block, .katex, .footnotes, svg, [hidden], script, style';
const DELIMS = { STRONG: ['**', '__'], EM: ['*', '_'], S: ['~~'], MARK: ['=='], CODE: ['`'] };

export function sourceSelection(root, source) {
  const sel = window.getSelection();
  if (!sel || sel.isCollapsed) return { selected: false };
  const unresolved = { selected: true };
  if (sel.rangeCount !== 1) return unresolved;
  const range = sel.getRangeAt(0);
  if (!root.contains(range.commonAncestorContainer)) return unresolved;
  const starts = [0], parts = [];
  for (const m of source.matchAll(/\r\n?|\n/g)) starts.push(m.index + m[0].length);
  for (const block of root.children) {
    if (!range.intersectsNode(block)) continue;
    if (!block._live) return unresolved;
    const from = starts[block._l], to = starts[block._e] ?? source.length;
    if (from === undefined || !locate(block, source.slice(from, to), from, range, parts)) return unresolved;
  }
  if (!parts.length) return unresolved;
  for (let i = 1; i < parts.length; i++) {
    const gap = source.slice(parts[i - 1].end, parts[i].start);
    if (!/^[\s*_~=`#>+.-]*$/.test(gap.replace(/\n[ \t]*\d+[.)][ \t]+/g, '\n'))) return unresolved;
  }
  const location = boundary(source, parts[0], parts.at(-1), true), end = boundary(source, parts.at(-1), parts[0], false);
  return location !== null && end !== null && end > location ? { selected: true, location, length: end - location } : unresolved;
}

function locate(block, markdown, base, range, parts) {
  const walker = document.createTreeWalker(block, NodeFilter.SHOW_TEXT), runs = [];
  for (let node; (node = walker.nextNode()); ) {
    if (node.parentElement.closest(SKIP)) { if (range.intersectsNode(node)) return false; continue; }
    for (const m of node.data.matchAll(/[^\r\n]+/g)) {
      const value = m[0]; if (!value.trim()) continue;
      const start = markdown.indexOf(value, runs.at(-1)?.end ?? 0); if (start < 0) return false;
      const run = { value, start, end: start + value.length }; runs.push(run);
      if (!range.intersectsNode(node)) continue;
      const a = node === range.startContainer ? Math.max(0, range.startOffset - m.index) : 0;
      const b = node === range.endContainer ? Math.min(value.length, range.endOffset - m.index) : value.length;
      if (a >= b) continue;
      run.selected = true; parts.push({ node, start: base + start + a, end: base + start + b });
    }
  }
  for (let i = runs.length - 1, limit = markdown.length; i >= 0; i--) {
    limit = markdown.lastIndexOf(runs[i].value, limit - runs[i].value.length);
    if (runs[i].selected && limit !== runs[i].start) return false;
  }
  return true;
}

function boundary(source, part, other, left) {
  let off = left ? part.start : part.end;
  for (let el = part.node.parentElement; el && !el.contains(other.node); el = el.parentElement) {
    if (el.tagName === 'A' || el.tagName === 'PRE') return null;
    const markers = DELIMS[el.tagName]; if (!markers) continue;
    const mark = markers.find((m) => (left ? source.endsWith(m, off) : source.startsWith(m, off)));
    if (!mark) return null;
    off += left ? -mark.length : mark.length;
  }
  return off;
}
