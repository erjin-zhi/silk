function commonPairs(before, after) {
  const pos = new Map(), tails = [], common = [];
  for (let j = 0; j < after.length; j++) { let e = pos.get(after[j]); if (!e) pos.set(after[j], (e = { indices: [], next: 0 })); e.indices.push(j); }
  for (let i = 0; i < before.length; i++) {
    const m = pos.get(before[i]); if (!m) continue;
    const { indices } = m; let first = 0, end = indices.length;
    if (end > 8) { const last = tails.at(-1)?.j ?? -1; while (m.next < end && indices[m.next] <= last) m.next++; first = m.next; end = Math.min(first + 1, end); }
    for (let k = end - 1; k >= first; k--) {
      const j = indices[k]; let lo = 0, hi = tails.length;
      while (lo < hi) { const mid = (lo + hi) >>> 1; tails[mid].j < j ? (lo = mid + 1) : (hi = mid); }
      if (tails[lo]?.j !== j) tails[lo] = { i, j, prev: tails[lo - 1] };
    }
  }
  for (let p = tails.at(-1); p; p = p.prev) common.push(p);
  return common.reverse();
}

export function compareBlocks(before, after) {
  const rows = [], common = commonPairs(before.map((b) => b.html), after.map((b) => b.html));
  common.push({ i: before.length, j: after.length });
  let i = 0, j = 0;
  for (const p of common) {
    while (i < p.i || j < p.j) {
      const left = i < p.i ? before[i++] : null, right = j < p.j ? after[j++] : null;
      rows.push({ before: left, after: right, changed: left?.html !== right?.html });
    }
    if (i < before.length) rows.push({ before: before[i++], after: after[j++], changed: false });
  }
  return rows;
}

const graphemes = new Intl.Segmenter('zh-CN', { granularity: 'grapheme' });
const words = new Intl.Segmenter('zh-CN', { granularity: 'word' });

export function changedSpan(before, after) {
  if (before === after) return null;
  const a = Array.from(graphemes.segment(before), (p) => p.segment), b = Array.from(graphemes.segment(after), (p) => p.segment);
  const limit = Math.min(a.length, b.length);
  let i = 0, start = 0, j = 1, suffix = 0;
  while (i < limit && a[i] === b[i]) start += a[i++].length;
  while (j <= limit - i && a.at(-j) === b.at(-j)) suffix += a.at(-j++).length;
  return { start, beforeEnd: before.length - suffix, afterEnd: after.length - suffix };
}

export function changedRanges(before, after) {
  const ranges = { before: [], after: [] };
  if (before === after || before.length + after.length > 16000) return ranges;
  const seg = (t) => Array.from(words.segment(t), ({ segment, index }) => ({ segment, index }));
  const a = seg(before), b = seg(after), common = commonPairs(a.map((w) => w.segment), b.map((w) => w.segment));
  common.push({ i: a.length, j: b.length });
  let left = 0, right = 0;
  for (const { i, j } of common) {
    const endA = a[i]?.index ?? before.length, endB = b[j]?.index ?? after.length;
    const span = changedSpan(before.slice(left, endA), after.slice(right, endB));
    if (span) {
      if (span.beforeEnd > span.start) ranges.before.push([left + span.start, left + span.beforeEnd]);
      if (span.afterEnd > span.start) ranges.after.push([right + span.start, right + span.afterEnd]);
    }
    left = endA + (a[i]?.segment.length ?? 0); right = endB + (b[j]?.segment.length ?? 0);
  }
  return ranges;
}

// 只留改动和前后各 context 段，其余连续未改动的段落折成一段 { hidden: [...] }。context 为 null 时全部保留。
export function foldRows(rows, context) {
  if (context == null) return rows.map((row) => ({ row }));
  const keep = rows.map(() => false);
  rows.forEach((r, i) => { if (r.changed) for (let k = Math.max(0, i - context); k <= Math.min(rows.length - 1, i + context); k++) keep[k] = true; });
  const out = [];
  for (let i = 0; i < rows.length; ) {
    if (keep[i]) { out.push({ row: rows[i++] }); continue; }
    const hidden = []; while (i < rows.length && !keep[i]) hidden.push(rows[i++]);
    out.push({ hidden });
  }
  return out;
}
