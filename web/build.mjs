import { build } from 'esbuild';
import { cpSync, existsSync, mkdirSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const out = join(here, '..', 'Resources', 'Preview');
const modules = join(here, 'node_modules');
const cacheDir = join(modules, '.cache');
mkdirSync(join(out, 'katex', 'fonts'), { recursive: true });
mkdirSync(cacheDir, { recursive: true });

const written = new Set();
function writeIfChanged(buf, to) {
  written.add(to);
  const data = typeof buf === 'string' ? Buffer.from(buf) : buf;
  if (existsSync(to) && statSync(to).size === data.length && readFileSync(to).equals(data)) return;
  writeFileSync(to, data);
}
function copy(from, to) {
  written.add(to);
  if (existsSync(to) && statSync(to).size === statSync(from).size && readFileSync(to).equals(readFileSync(from))) return;
  cpSync(from, to);
}

const browserDepsPlugin = {
  name: 'browser-deps',
  setup(b) {
    b.onResolve({ filter: /^\.\/deps\.js$/ }, () => ({ path: 'browser-deps', namespace: 'virtual' }));
    b.onLoad({ filter: /.*/, namespace: 'virtual' }, () => ({
      contents: 'export const deps = { katex: null, hljs: null, needKatex: false, needHljs: false };',
      loader: 'js',
    }));
  },
};

const common = { bundle: true, minify: true, format: 'iife', target: 'safari26', legalComments: 'none' };
const previewOut = await build({ ...common, entryPoints: [join(here, 'src', 'preview.js')], write: false, plugins: [browserDepsPlugin] });
writeIfChanged(previewOut.outputFiles[0].contents, join(out, 'preview.js'));

const katexOut = await build({ ...common, stdin: { contents: 'import k from "katex"; window.katex = k;', resolveDir: here }, write: false });
writeIfChanged(katexOut.outputFiles[0].contents, join(out, 'katex.min.js'));

const hljsOut = await build({ ...common, stdin: { contents: 'import h from "highlight.js/lib/common"; window.hljs = h;', resolveDir: here }, write: false });
writeIfChanged(hljsOut.outputFiles[0].contents, join(out, 'hljs.min.js'));

const cssOut = await build({ entryPoints: [join(here, 'src', 'style.css')], bundle: true, minify: true, target: 'safari26', write: false });
const minCSS = cssOut.outputFiles[0].text;
writeIfChanged(minCSS, join(out, 'style.css'));
writeIfChanged(readFileSync(join(here, 'src', 'index.html'), 'utf8').replace('/*INLINE_CSS*/', minCSS), join(out, 'index.html'));

const imageCSS = await build({ entryPoints: [join(here, 'src', 'image.css')], bundle: true, minify: true, loader: { '.svg': 'dataurl' }, target: 'safari26', write: false });
writeIfChanged(imageCSS.outputFiles[0].contents, join(out, 'image.css'));

copy(join(modules, 'mermaid', 'dist', 'mermaid.min.js'), join(out, 'mermaid.min.js'));
copy(join(modules, 'katex', 'dist', 'katex.min.css'), join(out, 'katex', 'katex.min.css'));
for (const name of readdirSync(join(modules, 'katex', 'dist', 'fonts'))) {
  if (name.endsWith('.woff2')) copy(join(modules, 'katex', 'dist', 'fonts', name), join(out, 'katex', 'fonts', name));
}
function prune(dir) {
  for (const name of readdirSync(dir)) {
    const p = join(dir, name);
    if (statSync(p).isDirectory()) prune(p);
    else if (!written.has(p)) rmSync(p);
  }
}
prune(out);
console.log('预览页已生成：', out);
