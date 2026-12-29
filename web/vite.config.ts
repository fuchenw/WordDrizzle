import { createReadStream, stat, existsSync } from 'node:fs';
import { AVAILABLE_STARDICTS } from './constants';
import path from 'path';
import { defineConfig, type Plugin, type Connect } from 'vite';
import react from '@vitejs/plugin-react';

// Keep the old URL and reading origin. Do not move or copy private files. In each
// new checkout web/public is preferred; legacy repo-root public is a local fallback.
function localDictionary(root: string, middlewares: Connect.Server) {
  // Intercept only the known data files, in dev and preview alike.
  const files = new Set(['data/frequency.json', 'data/coca20000.json', ...AVAILABLE_STARDICTS.flatMap(
    d => ['idx', 'dict'].map(ext => d.folder + '/' + d.baseName + '.' + ext)
  )]);
  middlewares.use('/public', (req, res) => {
    const name = (req.url ?? '').split('?')[0].slice(1);
    if (!files.has(name) || !['GET', 'HEAD'].includes(req.method ?? '')) {
      res.writeHead(404).end();
      return;
    }
    const primary = path.join(root, 'public');
    const legacy = path.join(root, '..', 'public');
    // Always select a complete StarDict pair from the same location.
    // If either of the new pair exists, require both there: never silently
    // combine an old idx with a new dict, or hide a half-installed pair.
    const dictionary = AVAILABLE_STARDICTS.find(d => name.startsWith(d.folder + '/'));
    let assetRoot = primary;
    if (dictionary) {
      const basename = path.join(primary, dictionary.folder, dictionary.baseName);
      if (!existsSync(basename + '.idx') && !existsSync(basename + '.dict')) assetRoot = legacy;
      const pair = path.join(assetRoot, dictionary.folder, dictionary.baseName);
      if (!existsSync(pair + '.idx') || !existsSync(pair + '.dict')) return res.writeHead(404).end();
    } else if (!existsSync(path.join(primary, name))) {
      assetRoot = legacy;
    }
    const file = path.join(assetRoot, name);
    stat(file, (error, info) => {
      if (error || !info.isFile()) return res.writeHead(404).end();
      const range = req.headers.range?.match(/^bytes=(\d+)-(\d*)$/);
      const start = range ? Number(range[1]) : 0;
      const end = range?.[2] ? Math.min(Number(range[2]), info.size - 1) : info.size - 1;
      if (start > end || (req.headers.range && !range)) {
        res.writeHead(416, { 'Content-Range': 'bytes */' + info.size }).end();
        return;
      }
      res.setHeader('Content-Type', name.endsWith('.json') ? 'application/json' : 'application/octet-stream');
      res.setHeader('Accept-Ranges', 'bytes');
      res.setHeader('Content-Length', end - start + 1);
      if (range) res.setHeader('Content-Range', 'bytes ' + start + '-' + end + '/' + info.size);
      res.writeHead(range ? 206 : 200);
      if (req.method === 'HEAD') return res.end();
      const stream = createReadStream(file, { start, end });
      res.on('close', () => stream.destroy());
      stream.on('error', () => res.destroy()).pipe(res);
    });
  });
}
function dictionaryPlugin(): Plugin {
  return {
    name: 'local-dictionary',
    configureServer(server) { localDictionary(server.config.root, server.middlewares); },
    configurePreviewServer(server) { localDictionary(server.config.root, server.middlewares); }
  };
}

export default defineConfig({
  // Never copy personal resources into a distributable build.
  publicDir: false,
  server: { port: 3000, host: '127.0.0.1' },
  plugins: [react(), dictionaryPlugin()],
  resolve: {
    alias: {
      '@': path.resolve(__dirname, '.'),
    }
  }
});
