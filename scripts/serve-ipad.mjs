import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { networkInterfaces } from 'node:os';

const html = await readFile('dist-ipad/index.html');
const port = Number(process.env.PORT || 9090);
const lan = process.argv.includes('--lan');
createServer((req, res) => {
  if (!['/', '/index.html'].includes(req.url) || req.method !== 'GET') {
    res.writeHead(404).end();
    return;
  }
  res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' });
  res.end(html);
}).listen(port, lan ? '0.0.0.0' : '127.0.0.1', () => {
  for (const connection of Object.values(networkInterfaces()).flat()) {
    if (connection.family === 'IPv4' && (lan || connection.internal)) {
      console.log('WordDrizzle http://%s:%d/', connection.address, port);
    }
  }
});
