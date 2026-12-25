// Shows site/dist at the address that it has on GitHub Pages. Only for a look on your own computer.
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const dist = path.join(path.dirname(fileURLToPath(import.meta.url)), 'dist');
const base = '/service-deployment-toolkit/';
const types = { '.html': 'text/html; charset=utf-8', '.css': 'text/css', '.js': 'text/javascript', '.json': 'application/json', '.svg': 'image/svg+xml', '.png': 'image/png', '.woff2': 'font/woff2' };

http.createServer((request, response) => {
  const { pathname } = new URL(request.url, 'http://localhost');
  let file = path.join(dist, pathname.startsWith(base) ? decodeURIComponent(pathname.slice(base.length)) : '404.html');
  if (pathname.endsWith('/')) file = path.join(file, 'index.html');
  const found = file.startsWith(dist) && fs.existsSync(file) && fs.statSync(file).isFile();
  if (!found) file = path.join(dist, '404.html');
  response.writeHead(found ? 200 : 404, { 'Content-Type': types[path.extname(file)] ?? 'application/octet-stream' });
  fs.createReadStream(file).pipe(response);
}).listen(4173, '127.0.0.1', () => console.log(`http://127.0.0.1:4173${base}`));
