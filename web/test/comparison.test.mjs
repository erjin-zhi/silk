import { test } from 'node:test';
import assert from 'node:assert/strict';
import { changedRanges, changedSpan, compareBlocks } from '../src/comparison.js';
import { renderBlocks } from '../src/markdown.js';

test('比较最终排版：等效 Markdown 保持不变，只有格式变化也能识别', () => {
  const before = renderBlocks('# 计划\n\n**本周**\n\n重点').blocks;
  const after = renderBlocks('计划\n===\n\n__本周__\n\n**重点**').blocks;
  const rows = compareBlocks(before, after);
  assert.deepEqual(rows.map((r) => r.changed), [false, false, true]);
  assert.equal(rows[2].before, before[2]);
  assert.equal(rows[2].after, after[2]);
});

const blocks = (values) => values.map((html) => ({ html }));
const pairs = (a, b) => compareBlocks(blocks(a), blocks(b)).map((r) => [r.before?.html, r.after?.html]);

test('插入、改写和删除只在对应位置留空，重复段落不会打乱后文', () => {
  assert.deepEqual(pairs(['甲', '旧', '甲', '乙', '丙'], ['新增', '甲', '新', '补充', '甲', '丙']), [
    [undefined, '新增'], ['甲', '甲'], ['旧', '新'], [undefined, '补充'],
    ['甲', '甲'], ['乙', undefined], ['丙', '丙'],
  ]);
  assert.deepEqual(compareBlocks([], []), []);
  assert.deepEqual(compareBlocks([], blocks(['甲'])), [{ before: null, after: { html: '甲' }, changed: true }]);
  assert.deepEqual(compareBlocks(blocks(['乙']), []), [{ before: { html: '乙' }, after: null, changed: true }]);
});

test('大量重复块也能保留每侧的原顺序和所有块', () => {
  const repeated = Array(12000).fill('<hr>');
  const before = blocks(repeated);
  const after = blocks(['前言', ...repeated, '总结']);
  const rows = compareBlocks(before, after);
  assert.equal(rows.length, after.length);
  assert.equal(rows.filter((r) => r.changed).length, 2);
  assert.ok(rows.every((r, index) => r.after === after[index] && r.before === (before[index - 1] ?? null)));
  const sections = blocks(Array.from({ length: 100 }, (_, i) => [i.toString(), '<hr>']).flat());
  const added = compareBlocks(sections, [{ html: '<hr>' }, ...sections]);
  assert.equal(added.filter((r) => r.changed).length, 1);
});

test('行内标注按 UTF-16 定位，避免拆开组合字符和表情', () => {
  assert.equal(changedSpan('相同', '相同'), null);
  assert.deepEqual(changedSpan('🌿收到18条', '🌿收到120条'), { start: 5, beforeEnd: 6, afterEnd: 7 });
  assert.deepEqual(changedSpan('本周', '本周末'), { start: 2, beforeEnd: 2, afterEnd: 3 });
  assert.deepEqual(changedSpan('a\u0301b', 'ab'), { start: 0, beforeEnd: 2, afterEnd: 1 });
  assert.deepEqual(changedSpan('👩‍💻开发', '👩‍🏫开发'), { start: 0, beforeEnd: 5, afterEnd: 5 });
  assert.deepEqual(changedSpan('甲甲', '甲'), { start: 1, beforeEnd: 2, afterEnd: 1 });
});

test('同一段里多处改写保留中间未变的统计数字', () => {
  const before = '这周完成 18 项，其中 12 项已上线，还有 6 项等验收。';
  const after = '本周交付 18 项，其中 12 项已上线，剩余 6 项进入验收。';
  const ranges = changedRanges(before, after);
  for (const [text, edits] of [[before, ranges.before], [after, ranges.after]]) {
    assert.ok(edits.length > 1);
    for (const [start, end] of edits) assert.doesNotMatch(text.slice(start, end), /[0-9]/);
  }
  assert.deepEqual(changedRanges('👩‍💻完成 18 项', '👩‍💻完成 28 项'), { before: [[8, 9]], after: [[8, 9]] });
});

test('只保留改动和前后各一段，其余未改动的折叠起来', async () => {
  const { foldRows } = await import('../src/comparison.js');
  const rows = [0, 0, 0, 1, 0, 0, 0, 0, 1, 0].map((c, i) => ({ i, changed: !!c }));
  const shape = foldRows(rows, 1).map((x) => (x.hidden ? `折${x.hidden.length}` : x.row.i));
  assert.deepEqual(shape, ['折2', 2, 3, 4, '折2', 7, 8, 9]);
  assert.deepEqual(foldRows(rows, null).length, rows.length);
  assert.deepEqual(foldRows(rows.map((r) => ({ ...r, changed: false })), 1).map((x) => x.hidden?.length), [10]);
});

test('改动按处配对，纯删除和纯新增的一侧是空区间；原文片段截到句子边界', async () => {
  const { changedPairs, originalSnippet } = await import('../src/comparison.js');
  const before = '第一句不变。这里要删掉一些字，然后继续。最后一句。', after = '第一句不变。这里，然后继续补充。最后一句。';
  const pairs = changedPairs(before, after);
  assert.ok(pairs.some((p) => p.before[1] > p.before[0] && p.after[1] === p.after[0]));
  assert.ok(pairs.some((p) => p.before[1] === p.before[0] && p.after[1] > p.after[0]));
  const cut = pairs.find((p) => p.after[1] === p.after[0]);
  const snip = originalSnippet(before, cut.before);
  assert.equal(snip.prefix + snip.removed + snip.suffix, '这里要删掉一些字，然后继续。');
  assert.ok(snip.removed.length > 0 && !snip.prefix.includes('第一句'));
});
