import { readFile, writeFile, mkdir, mkdtemp, rename, rm } from 'node:fs/promises';
import { basename, join } from 'node:path';
import { parse } from 'acorn';
import JSZip from 'jszip';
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
const demo = await sampleBook();
const demoBook = { name: 'Morning Walk.epub', size: demo.length, source: demo.toString('base64') };
if (!books.length) books.push(demoBook);

const code = await text('node_modules/jszip/dist/jszip.min.js') + '\n;\n' +
  await text('node_modules/.cache/worddrizzle-ipad.js');
parse(code, { ecmaVersion: 5 });
if (/<\/script/i.test(code)) throw new Error('Inline script contains a closing tag');
const css = await text('ipad/style.css');
const template = await text('ipad/index.html');
const bodyMarker = '<body data-wd-bench="0">';
if (template.split(bodyMarker).length !== 2) {
  throw new Error('Expected exactly one inactive iPad bench body marker');
}

function render(page, data) {
  const payload = JSON.stringify(data).replace(/</g, '\\u003c');
  return page
    .replace('/* STYLES */', () => css)
    .replace('>DATA<', () => '>' + payload + '<')
    .replace('/* RUNTIME */', () => code);
}

const html = render(template, { words, books });
// Keep the benchmark independent of normal dictionaries and supplied EPUBs.
const benchArchive = await JSZip.loadAsync(demo);
const extraParagraph = '<p>A dog follows the path along the river. A little boat passes the stone bridge and returns to the quiet shore.</p>';
// Two pages per chapter let the same fixture exercise both kinds of page turn.
for (const chapter of ['book/one.xhtml', 'book/two.xhtml']) {
  const content = await benchArchive.file(chapter).async('string');
  benchArchive.file(chapter, content.replace('</body>', () => extraParagraph.repeat(15) + '</body>'));
}
const benchBook = await benchArchive.generateAsync({ type: 'nodebuffer', compression: 'DEFLATE' });
const bench = render(template.replace(bodyMarker, '<body data-wd-bench="1">'), {
  words: { dog: [4, '狗'], river: [4, '河流'] },
  books: [{ name: demoBook.name, size: benchBook.length, source: benchBook.toString('base64') }]
});
const output = 'dist-ipad';
await mkdir(output, { recursive: true });
const temporary = await mkdtemp(join(output, '.build-'));
try {
  for (const [name, content] of [
    ['index.html', html],
    ['WordDrizzle-TouchOpt.html', html],
    ['WordDrizzle-TouchOpt-Bench.html', bench]
  ]) {
    // Rename rather than truncating an existing output that might be a link.
    const draft = join(temporary, name);
    await writeFile(draft, content);
    await rename(draft, join(output, name));
    console.log('ES5 OK · %s · %d KiB', join(output, name), Math.round(Buffer.byteLength(content) / 1024));
  }
} finally {
  await rm(temporary, { recursive: true, force: true });
}
