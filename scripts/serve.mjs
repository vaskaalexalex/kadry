import http from 'node:http';
import fs from 'node:fs/promises';
import { extname, resolve, sep } from 'node:path';
const types = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript',
  '.css': 'text/css',
  '.wasm': 'application/wasm',
  '.svg': 'image/svg+xml',
  '.jpg': 'image/jpeg',
  '.png': 'image/png',
  '.webmanifest': 'application/manifest+json',
};
const root = resolve('dist');
http
  .createServer(async (req, res) => {
    const { pathname } = new URL(req.url, 'http://localhost');
    const path = resolve(root, pathname.slice('/kadry/'.length) || 'index.html');
    if (pathname.startsWith('/kadry/') && path.startsWith(root + sep) && types[extname(path)]) {
      try {
        const file = await fs.readFile(path);
        res.setHeader('content-type', types[extname(path)]);
        res.end(file);
        return;
      } catch {}
    }
    res.writeHead(404).end();
  })
  .listen(4173, '127.0.0.1', () => console.log('http://127.0.0.1:4173/kadry/'));
