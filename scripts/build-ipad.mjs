import { readFile, writeFile, mkdir } from 'node:fs/promises';
import { basename } from 'node:path';
import { parse } from 'acorn';
import { sampleBook } from './fixture.mjs';

const text = path => readFile(path, 'utf8');
const args = process.argv.slice(2);
const dictionary = args.includes('--with-dictionary')
  ? JSON.parse(await text('public/data/coca20000.json')) : {};
const words = Object.create(null);
for (const [word, { level, definition }] of Object.entries(dictionary)) {
  words[word] = [level, definition];
}

const books = [];
const paths = args.filter(arg => arg !== '--with-dictionary');
for (const path of paths) {
  if (!/\.epub$/i.test(path)) throw new Error('Expected an EPUB path: ' + path);
  const data = await readFile(path);
  books.push({ name: basename(path), size: data.length, source: data.toString('base64') });
}
if (!books.length) {
  const demo = await sampleBook();
  books.push({ name: 'Morning Walk.epub', size: demo.length, source: demo.toString('base64') });
}

const code = await text('node_modules/jszip/dist/jszip.min.js') + '\n;\n' +
  await text('node_modules/.cache/worddrizzle-ipad.js');
parse(code, { ecmaVersion: 5 });
if (/<\/script/i.test(code)) throw new Error('Inline script contains a closing tag');
const data = JSON.stringify({ words, books }).replace(/</g, '\\u003c');
const css = await text('ipad/style.css');
const html = (await text('ipad/index.html'))
  .replace('/* STYLES */', () => css)
  .replace('>DATA<', () => '>' + data + '<')
  .replace('/* RUNTIME */', () => code);
await mkdir('dist-ipad', { recursive: true });
await writeFile('dist-ipad/index.html', html);
console.log('ES5 OK · dist-ipad/index.html · %d books · %d words · %d KiB',
  books.length, Object.keys(words).length, Math.round(Buffer.byteLength(html) / 1024));
