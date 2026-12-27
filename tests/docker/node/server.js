// The smallest application for docker/node/Dockerfile. GET /write writes to /data.
const fs = require('fs');
const server = require('http').createServer((request, response) => {
  if (request.url === '/health') return response.end('ok');
  if (request.url !== '/write') return response.writeHead(404).end();
  fs.writeFileSync('/data/file', 'written');
  response.end(fs.readFileSync('/data/file'));
});
server.listen(8080, () => console.log('listening on 8080'));
process.on('SIGTERM', () => server.close(() => process.exit(0)));
