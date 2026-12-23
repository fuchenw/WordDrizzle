import { createReadStream, stat } from 'node:fs';
import { AVAILABLE_STARDICTS } from './constants';
import path from 'path';
import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

export default defineConfig({
  // Never copy personal resources into a distributable build.
  publicDir: false,
  server: {
    port: 3000,
    host: '127.0.0.1',
  },
  plugins: [react(), {
    name: 'local-dictionary-preview',
    configurePreviewServer(server) {
      // Preview serves dist only. Expose just the local lookup files, never personal exports.
      const files = new Set(['data/frequency.json', 'data/coca20000.json', ...AVAILABLE_STARDICTS.flatMap(
        d => ['idx', 'dict'].map(ext => d.folder + '/' + d.baseName + '.' + ext)
      )]);
      server.middlewares.use('/public', (req, res) => {
        const name = (req.url ?? '').split('?')[0].slice(1);
        if (!files.has(name) || !['GET', 'HEAD'].includes(req.method ?? '')) {
          res.writeHead(404).end();
          return;
        }
        const file = path.join(server.config.root, 'public', name);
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
  }],
  resolve: {
    alias: {
      '@': path.resolve(__dirname, '.'),
    }
  }
});
