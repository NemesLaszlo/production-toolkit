// The smallest build for docker/static/Dockerfile: a page, and a file with a hash in its name, as Vite writes them.
const fs = require('fs');
fs.mkdirSync('dist/assets', { recursive: true });
fs.writeFileSync('dist/index.html', '<script src="/assets/app-1a2b3c.js"></script>');
fs.writeFileSync('dist/assets/app-1a2b3c.js', 'document.title = "my-app";');
