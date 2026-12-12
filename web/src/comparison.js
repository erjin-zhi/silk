// 按渲染后的 HTML 找顺序一致的公共块。用最长递增子序列对齐，避免为整篇文档建二维表。
function commonPairs(before, after) {
  const positions = new Map();
  for (let j = 0; j < after.length; j++) {
    const key = after[j];
    if (!positions.has(key)) positions.set(key, { indices: [], next: 0 });
    positions.get(key).indices.push(j);
  }

  const tails = [];
  for (let i = 0; i < before.length; i++) {
    const matches = positions.get(before[i]);
    if (!matches) continue;
    const { indices } = matches;
    // 大量重复的分隔线等只取上一个公共块之后的下一处，避免枚举所有组合。
    let first = 0, end = indices.length;
    if (indices.length > 8) {
      const last = tails.at(-1)?.j ?? -1;
      while (matches.next < indices.length && indices[matches.next] <= last) matches.next++;
      first = matches.next;
      end = Math.min(first + 1, indices.length);
    }
    // 倒序访问，防止同一原文块在一条序列里出现多次。
    for (let k = end - 1; k >= first; k--) {
      const j = indices[k];
      let lo = 0, hi = tails.length;
      while (lo < hi) {
        const mid = (lo + hi) >>> 1;
        if (tails[mid].j < j) lo = mid + 1;
        else hi = mid;
      }
      if (tails[lo]?.j !== j) tails[lo] = { i, j, prev: tails[lo - 1] };
    }
  }
  const common = [];
  for (let pair = tails.at(-1); pair; pair = pair.prev) common.push(pair);
  return common.reverse();
}

/** 相邻公共块之间的改动依次并排，多出的块在另一栏留空。保留原块以便定位和渲染。 */
export function compareBlocks(before, after) {
  const rows = [];
  let i = 0, j = 0;
  const common = commonPairs(before.map(b => b.html), after.map(b => b.html));
  common.push({ i: before.length, j: after.length });
  for (const pair of common) {
    while (i < pair.i || j < pair.j) {
      const left = i < pair.i ? before[i++] : null;
      const right = j < pair.j ? after[j++] : null;
      rows.push({ before: left, after: right, changed: left?.html !== right?.html });
    }
    if (i < before.length) rows.push({ before: before[i++], after: after[j++], changed: false });
  }
  return rows;
}

const graphemes = new Intl.Segmenter('zh-CN', { granularity: 'grapheme' });
const words = new Intl.Segmenter('zh-CN', { granularity: 'word' });

/** 按字素去掉相同的首尾，返回可直接交给 DOM Range 的 UTF-16 偏移。 */
export function changedSpan(before, after) {
  if (before === after) return null;
  const a = Array.from(graphemes.segment(before), (part) => part.segment);
  const b = Array.from(graphemes.segment(after), (part) => part.segment);
  const limit = Math.min(a.length, b.length);
  let i = 0, start = 0;
  while (i < limit && a[i] === b[i]) start += a[i++].length;
  let j = 1, suffix = 0;
  while (j <= limit - i && a.at(-j) === b.at(-j)) {
    suffix += a.at(-j).length;
    j++;
  }
  return { start, beforeEnd: before.length - suffix, afterEnd: after.length - suffix };
}

// 同段多处修改时保留中间未变化的词、数字等。长块只标段落，避免给大表格逐字分词。
export function changedRanges(before, after) {
  const ranges = { before: [], after: [] };
  if (before === after || before.length + after.length > 16000) return ranges;
  const split = text => Array.from(words.segment(text), ({ segment, index }) => ({ segment, index }));
  const a = split(before), b = split(after);
  const common = commonPairs(a.map(w => w.segment), b.map(w => w.segment));
  common.push({ i: a.length, j: b.length });
  let left = 0, right = 0;
  for (const { i, j } of common) {
    const endA = a[i]?.index ?? before.length;
    const endB = b[j]?.index ?? after.length;
    const span = changedSpan(before.slice(left, endA), after.slice(right, endB));
    if (span) {
      if (span.beforeEnd > span.start) ranges.before.push([left + span.start, left + span.beforeEnd]);
      if (span.afterEnd > span.start) ranges.after.push([right + span.start, right + span.afterEnd]);
    }
    left = endA + (a[i]?.segment.length ?? 0);
    right = endB + (b[j]?.segment.length ?? 0);
  }
  return ranges;
}
