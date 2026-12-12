// JS 字符串下标与 NSTextView 的 NSRange 都按 UTF-16 计。只在右键有选区时映射，
// 不改预览 DOM，也不在每次输入时构造全篇的位置表。
export function sourceSelection(root, source) {
  const selection = window.getSelection();
  if (!selection || selection.isCollapsed) return { selected: false };
  // 有选区却不能可靠定位时不能按全文处理。
  const unresolved = { selected: true };
  if (selection.rangeCount !== 1) return unresolved;
  const range = selection.getRangeAt(0);
  if (!root.contains(range.commonAncestorContainer)) return unresolved;

  const starts = [0];
  for (const match of source.matchAll(/\r\n?|\n/g)) starts.push(match.index + match[0].length);
  const parts = [];
  for (const block of root.children) {
    if (!range.intersectsNode(block)) continue;
    if (!block._live) return unresolved;
    const from = starts[block._l];
    const to = starts[block._e] ?? source.length;
    if (from === undefined || !locate(block, source.slice(from, to), from, range, parts)) return unresolved;
  }
  if (!parts.length) return unresolved;

  // 跨段、跨强调样式时保留中间的排版符号。拒绝把注释、隐藏链接地址等选区外内容带进去。
  for (let i = 1; i < parts.length; i++) {
    const gap = source.slice(parts[i - 1].end, parts[i].start);
    if (!/^[\s*_~=`#>+.-]*$/.test(gap.replace(/\n[ \t]*\d+[.)][ \t]+/g, '\n'))) return unresolved;
  }
  const first = parts[0];
  const last = parts.at(-1);
  const location = boundary(source, first, last, true);
  const end = boundary(source, last, first, false);
  if (location === null || end === null || end <= location) return unresolved;
  return { selected: true, location, length: end - location };
}

// 只在当前块的源码里，按 DOM 顺序从前后两端各找一遍。即使同段内有重名、同一列表
// 里有多个相同项，前后排出的选区位置一致才采用。保留原始 CRLF 和表情字符的偏移。
function locate(block, markdown, base, range, parts) {
  const walker = document.createTreeWalker(block, NodeFilter.SHOW_TEXT);
  const runs = [];
  for (let node; (node = walker.nextNode());) {
    if (node.parentElement.closest('.code-head, .callout-title, .front-matter, .mermaid-block, .katex, .footnotes, svg, [hidden], script, style')) {
      if (range.intersectsNode(node)) return false;
      continue;
    }
    for (const match of node.data.matchAll(/[^\r\n]+/g)) {
      const value = match[0];
      if (!value.trim()) continue;
      const start = markdown.indexOf(value, runs.at(-1)?.end ?? 0);
      if (start < 0) return false;
      const end = start + value.length;
      const run = { value, start, end };
      runs.push(run);
      if (!range.intersectsNode(node)) continue;
      const a = node === range.startContainer ? Math.max(0, range.startOffset - match.index) : 0;
      const b = node === range.endContainer ? Math.min(value.length, range.endOffset - match.index) : value.length;
      if (a >= b) continue;
      run.selected = true;
      parts.push({ node, start: base + start + a, end: base + start + b });
    }
  }
  let limit = markdown.length;
  for (let i = runs.length - 1; i >= 0; i--) {
    const run = runs[i];
    limit = markdown.lastIndexOf(run.value, limit - run.value.length);
    if (run.selected && limit !== run.start) return false;
  }
  return true;
}

// 只选中加粗文字时保留外侧 **。从加粗文字选到后面的正文时，开闭标记要成对纳入。
// 跨越了样式边界但只选到部分内容时，无法无损替换，交给用户在编辑器里确认。
const delimiters = { STRONG: ['**', '__'], EM: ['*', '_'], S: ['~~'], MARK: ['=='], CODE: ['`'] };
function boundary(source, part, other, left) {
  let offset = left ? part.start : part.end;
  for (let el = part.node.parentElement; el && !el.contains(other.node); el = el.parentElement) {
    if (el.tagName === 'A' || el.tagName === 'PRE') return null;
    const markers = delimiters[el.tagName];
    if (!markers) continue;
    const mark = markers.find((m) => left ? source.endsWith(m, offset) : source.startsWith(m, offset));
    if (!mark) return null;
    offset += left ? -mark.length : mark.length;
  }
  return offset;
}
