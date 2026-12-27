// Builds the documentation site from the Markdown files of this repository into site/dist.
// The files in docs/ stay the only place where the text lives. This script adds what a site needs: navigation, a search
// index, a table of contents, copy buttons. A link or an image that leads nowhere ends the build with an error.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import MarkdownIt from 'markdown-it';

const REPO = 'https://github.com/NemesLaszlo/production-toolkit';
const ORIGIN = 'https://nemeslaszlo.github.io';
const BASE = '/production-toolkit/';
const NAME = 'Production Toolkit';

const site = path.dirname(fileURLToPath(import.meta.url));
const root = path.dirname(site);
const dist = path.join(site, 'dist');

// Every page: [file, address, label in the navigation, note on the start page]
const groups = [
  { title: 'Start here', icon: 'flag', lead: 'What this toolkit does, and which guide fits your application.', pages: [
    ['README.md', 'overview', 'Overview', 'What you get, how it works'],
    ['docs/new-project.md', 'new-project', 'Start a new project', 'Seven steps, from the idea on'],
    ['docs/infrastructure.md', 'infrastructure', 'Plan the infrastructure', 'At a client or hosted, databases, sign-in'],
    ['docs/prepare-app.md', 'prepare-app', 'Prepare your application', 'Health check, settings, logs'],
    ['docs/choosing.md', 'choosing', 'Which way to run it', 'Linux, Docker, IIS or Kubernetes'],
    ['docs/first-app.md', 'first-app', 'Deploy your first app', 'Where to start, in two minutes'],
    ['docs/scripts.md', 'scripts', 'Which script does what', 'Every file, and what it changes'],
    ['docs/configuration.md', 'configuration', 'service.conf', 'All settings of the way with one command'],
  ] },
  { title: 'Deploy step by step', icon: 'terminal', lead: 'A ready file or a small script for each step, until your application is ready for its users.', pages: [
    ['docs/by-hand/linux.md', 'by-hand/linux', 'Deploy on Linux', 'systemd, update, backup'],
    ['docs/by-hand/docker.md', 'by-hand/docker', 'Deploy with Docker', 'Image, Compose, backup'],
    ['docs/by-hand/kubernetes.md', 'by-hand/kubernetes', 'Deploy to Kubernetes', 'Several copies, HTTPS, alerts'],
    ['docs/by-hand/https.md', 'by-hand/https', 'HTTPS with nginx', 'For Linux and Docker'],
    ['docs/by-hand/https-apache.md', 'by-hand/https-apache', 'HTTPS with Apache', 'When Apache already runs'],
    ['docs/by-hand/go-live-linux.md', 'by-hand/go-live-linux', 'Go live on Linux', 'Safe server, alerts, final check'],
    ['docs/by-hand/iis.md', 'by-hand/iis', 'Deploy to IIS', 'Site, certificate, Windows Authentication'],
    ['docs/by-hand/windows-service.md', 'by-hand/windows-service', 'Deploy on Windows', 'A service or a task, HTTPS'],
    ['docs/by-hand/go-live-windows.md', 'by-hand/go-live-windows', 'Go live on Windows', 'Safe server, alerts, final check'],
  ] },
  { title: 'Deploy with one command', icon: 'rocket', lead: 'You describe the application in service.conf, and one command does all steps.', pages: [
    ['docs/deploy/linux-service.md', 'deploy/linux-service', 'Linux service', 'With toolkit.sh and service.conf'],
    ['docs/deploy/docker-image.md', 'deploy/docker-image', 'Docker image', 'Build it, run it with service.conf'],
    ['docs/deploy/kubernetes.md', 'deploy/kubernetes', 'Kubernetes', 'With deploy.sh and values.yaml'],
    ['docs/deploy/iis.md', 'deploy/iis', 'Windows with IIS', 'ASP.NET Core and static sites'],
    ['docs/deploy/windows-service.md', 'deploy/windows-service', 'Windows service', 'Any other program'],
  ] },
  { title: 'Production in depth', icon: 'server', lead: 'Further than one server: pipelines, databases, several servers, company networks.', pages: [
    ['docs/production/README.md', 'production', 'Which guide?', 'For one server, several, or a cluster'],
    ['docs/production/linux.md', 'production/linux', 'Linux server', 'One long guide, from an empty server'],
    ['docs/production/windows.md', 'production/windows', 'Windows Server', 'Task Scheduler, services, IIS'],
    ['docs/production/docker.md', 'production/docker', 'Docker', 'An application with its database'],
    ['docs/production/several-servers.md', 'production/several-servers', 'Several servers', 'Load balancer, updates without a gap'],
    ['docs/production/kubernetes.md', 'production/kubernetes', 'Kubernetes', 'Helm chart, Gateway, monitoring'],
    ['docs/production/company.md', 'production/company', 'In a company', 'Firewall list, proxy, own certificates'],
  ] },
  { title: 'Platforms', icon: 'layers', lead: 'How each platform works inside, and the daily work with it.', pages: [
    ['docs/linux.md', 'linux', 'Linux', 'Commands, and what is installed'],
    ['docs/windows.md', 'windows', 'Windows', 'Tasks and services'],
    ['docs/docker.md', 'docker', 'Docker and Compose', 'Reference: volumes, ports, logs'],
    ['docs/kubernetes.md', 'kubernetes', 'Kubernetes', 'Reference: the Helm chart'],
    ['docs/scheduled-jobs.md', 'scheduled-jobs', 'Scheduled jobs', 'Jobs that can be trusted'],
    ['docs/reverse-proxy.md', 'reverse-proxy', 'Reverse proxy', 'nginx, Apache, IIS, HAProxy'],
  ] },
  { title: 'AI features', icon: 'spark', lead: 'Models in real applications: sources that are checked, people who decide.', pages: [
    ['docs/ai/README.md', 'ai', 'AI in an application', 'The pattern, and which guide'],
    ['docs/ai/configuration.md', 'ai/configuration', 'Services and models', 'Addresses, models, sign-in'],
    ['docs/ai/model-calls.md', 'ai/model-calls', 'Calling a model', 'Limits, retries, jobs'],
    ['docs/ai/rag.md', 'ai/rag', 'RAG with Azure AI Search', 'Answers with sources'],
    ['docs/ai/matching.md', 'ai/matching', 'Matching', 'Long lists and people'],
    ['docs/ai/documents.md', 'ai/documents', 'Document workflows', 'Stations, proposals, approvals'],
    ['docs/ai/safety.md', 'ai/safety', 'Safety', 'Text from outside, rights, data'],
    ['docs/ai/quality.md', 'ai/quality', 'Quality', 'Test questions and numbers'],
    ['docs/ai/coding-agents.md', 'ai/coding-agents', 'Coding agents', 'Loops, gates, a small factory'],
  ] },
  { title: 'Security and operations', icon: 'shield', lead: 'Few rights, safe updates, and what to do when something breaks.', pages: [
    ['docs/security.md', 'security', 'Security', 'Rights, secrets, a checklist'],
    ['docs/hardening.md', 'hardening', 'Hardening', 'Every setting, and why'],
    ['docs/operations.md', 'operations', 'Operations', 'Updates, versions, backups'],
    ['docs/troubleshooting.md', 'troubleshooting', 'Troubleshooting', 'From message to reason'],
  ] },
  { title: 'Project', icon: 'book', lead: 'Why it is built like this, what is new, and how to help.', pages: [
    ['docs/design.md', 'design', 'Design', 'Decisions, lessons and tests'],
    ['CHANGELOG.md', 'changelog', "What's new", 'Changes, newest first'],
    ['CONTRIBUTING.md', 'contributing', 'Contributing', 'Reports and pull requests'],
  ] },
];

const icons = {
  rocket: '<path d="M5 15c-1.500 1.200-2 5-2 5s3.800-.5 5-2"/><path d="M9 15l-3-3c1.500-5 5-9 14-9 0 9-4 12.500-9 14l-2-2Z"/><path d="M6.500 11H3l2.500-3.500L9 7M13 17.500V21l3.500-2.500L17 15"/><circle cx="14.500" cy="9.500" r="1.500"/>',
  flag: '<path d="M5 21V4m0 0h12l-2.500 4L17 12H5"/>',
  server: '<rect x="3" y="4" width="18" height="7" rx="2"/><rect x="3" y="13" width="18" height="7" rx="2"/><path d="M7 7.500h.01M7 16.500h.01M11 7.500h6M11 16.500h6"/>',
  spark: '<path d="M12 3l1.900 5.100L19 10l-5.100 1.900L12 17l-1.900-5.100L5 10l5.100-1.900L12 3Z"/><path d="M19 16v5M16.500 18.500h5"/>',
  layers: '<path d="m12 3 9 5-9 5-9-5 9-5Z"/><path d="m3 12.500 9 5 9-5"/><path d="m3 17 9 5 9-5"/>',
  shield: '<path d="M12 3 4 6v6c0 5 3.500 8 8 9 4.500-1 8-4 8-9V6l-8-3Z"/><path d="m9 12 2 2 4-4"/>',
  terminal: '<rect x="3" y="4" width="18" height="16" rx="1.5"/><path d="m7 9 3 3-3 3M12.5 15H17"/>',
  book: '<path d="M4 5a2 2 0 0 1 2-2h13v15H6a2 2 0 0 0-2 2V5Z"/><path d="M4 20a2 2 0 0 0 2 2h13v-4"/>',
  search: '<circle cx="11" cy="11" r="7"/><path d="m21 21-4.300-4.300"/>',
  menu: '<path d="M4 6h16M4 12h16M4 18h10"/>',
  close: '<path d="M18 6 6 18M6 6l12 12"/>',
  moon: '<path d="M21 12.800A9 9 0 1 1 11.200 3 7 7 0 0 0 21 12.800Z"/>',
  sun: '<circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M4.900 4.900l1.400 1.400M17.700 17.700l1.400 1.400M2 12h2M20 12h2M4.900 19.100l1.400-1.400M17.700 6.300l1.400-1.400"/>',
  left: '<path d="m15 18-6-6 6-6"/>',
  right: '<path d="m9 18 6-6-6-6"/>',
};
const icon = (name, size = 20) =>
  `<svg class="icon icon-${name}" width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${icons[name]}</svg>`;
const github = '<svg class="icon" width="20" height="20" viewBox="0 0 16 16" fill="currentColor" aria-hidden="true"><path d="M8 0a8 8 0 0 0-2.530 15.590c.4.070.550-.170.550-.380v-1.340c-2.230.480-2.700-1.070-2.700-1.070-.360-.920-.890-1.170-.890-1.170-.730-.5.050-.490.050-.490.810.060 1.230.830 1.230.830.720 1.230 1.880.870 2.340.670.070-.520.280-.870.5-1.070-1.780-.2-3.640-.890-3.640-3.950 0-.870.310-1.590.820-2.150-.080-.2-.360-1.020.080-2.120 0 0 .670-.210 2.200.820a7.650 7.650 0 0 1 4 0c1.530-1.040 2.200-.820 2.200-.820.440 1.100.160 1.920.080 2.120.510.560.820 1.270.820 2.150 0 3.070-1.870 3.750-3.650 3.950.290.250.540.730.540 1.480v2.190c0 .210.150.460.550.380A8 8 0 0 0 8 0Z"/></svg>';

const problems = [];
const escape = (text) => text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
const url = (address) => BASE + (address ? `${address}/` : '');
const pages = groups.flatMap((group) => group.pages.map(([file, address, label, note]) => ({ file, address, label, note, group })));
const byFile = new Map(pages.map((page) => [page.file, page]));

// A new guide has to get its place in the navigation.
for (const folder of ['docs', 'docs/deploy', 'docs/by-hand', 'docs/production', 'docs/ai']) {
  for (const name of fs.readdirSync(path.join(root, folder))) {
    if (name.endsWith('.md') && !byFile.has(`${folder}/${name}`)) problems.push(`${folder}/${name} is not in the navigation (site/build.mjs)`);
  }
}

// ---- links and images ----------------------------------------------------------------------------------------------

function resolveLink(href, page) {
  if (/^[a-z][a-z0-9+.-]*:/i.test(href)) return { href, external: /^https?:/i.test(href) };
  const [target, hash] = href.split('#');
  const anchor = hash === undefined ? '' : `#${hash}`;
  const file = target ? path.posix.normalize(path.posix.join(path.posix.dirname(page.file), decodeURI(target))).replace(/\/$/, '') : page.file;
  const known = byFile.get(file) ?? byFile.get(`${file}/README.md`);
  if (known) {
    if (hash) page.anchors.push([known, hash, href]);
    return { href: (target ? url(known.address) : '') + anchor, external: false };
  }
  const full = path.join(root, file);
  if (!fs.existsSync(full)) {
    problems.push(`${page.file}: ${href} does not exist`);
    return { href, external: false };
  }
  return { href: `${REPO}/${fs.statSync(full).isDirectory() ? 'tree' : 'blob'}/main/${file}${anchor}`, external: true };
}

const usedImages = new Set();
function imageHtml(token, page) {
  const file = path.posix.normalize(path.posix.join(path.posix.dirname(page.file), token.attrGet('src')));
  const full = path.join(root, file);
  if (!file.startsWith('docs/diagrams/') || !fs.existsSync(full)) {
    problems.push(`${page.file}: the image ${token.attrGet('src')} does not exist in docs/diagrams`);
    return '';
  }
  usedImages.add(file);
  // A PNG names its size in its first bytes. With it, the text does not jump while the image loads.
  const head = fs.readFileSync(full).subarray(16, 24);
  const [width, height] = [head.readUInt32BE(0), head.readUInt32BE(4)];
  return `<img src="${BASE}diagrams/${path.posix.basename(file)}" alt="${escape(token.content)}" width="${width}" height="${height}" loading="lazy" decoding="async">`;
}

// ---- one page ------------------------------------------------------------------------------------------------------

// The same ids as GitHub, so that a link works in both places.
function slugger() {
  const seen = new Map();
  return (text) => {
    const id = text.trim().toLowerCase().replace(/[^\p{L}\p{N}\p{M}\s_-]/gu, '').replace(/\s/g, '-');
    const count = seen.get(id) ?? 0;
    seen.set(id, count + 1);
    return count ? `${id}-${count}` : id;
  };
}

const plain = (tokens) => (tokens ?? []).map((t) => (['text', 'code_inline', 'image'].includes(t.type) ? t.content : t.type.endsWith('break') ? ' ' : '')).join('');

/** Comments are dimmed, and nothing else is coloured. */
function code(content, language) {
  const hash = ['', 'bash', 'sh', 'powershell', 'ini', 'yaml', 'dockerfile', 'nginx', 'apache', 'text'].includes(language);
  return escape(content.replace(/\n$/, '')).split('\n')
    .map((line) => (hash ? line.replace(/^(\s*#.*|.*?\S\s{2,}(?=# ))(.*)$/, (all, first, rest) => (first.trimStart().startsWith('#') ? `<span class="dim">${all}</span>` : `${first}<span class="dim">${rest}</span>`)) : line))
    .join('\n');
}

/** Code in a sentence or a table: a word such as service.conf stays in one piece, and a long path breaks after a / or a =, never inside of a name. */
function inlineCode(content) {
  const word = (text) => (text.length <= 28 ? `<span class="whole">${escape(text)}</span>` : escape(text).replace(/(\/+|\\+|=|,|_)(?=[^/\\])/g, '$1<wbr>'));
  return `<code>${content.split(' ').map(word).join(' ')}</code>`;
}

function render(page) {
  const md = new MarkdownIt({ html: false, linkify: false });
  const nextId = slugger();
  page.anchors = [];
  page.ids = new Set();
  let source = fs.readFileSync(path.join(root, page.file), 'utf8');
  // The logo, the badges and the link to this site belong to GitHub.
  if (page.file === 'README.md') {
    source = source.replace(/^\[!\[[^\]]*\]\(https:[^\n]*\n/gm, '').replace(/^<img [^\n]*\n/m, '').replace(/^\*\*\[Read the documentation as a website\][^\n]*\n/m, '');
  }

  md.renderer.rules.image = (tokens, index) => imageHtml(tokens[index], page);
  md.renderer.rules.code_inline = (tokens, index) => inlineCode(tokens[index].content);
  md.renderer.rules.table_open = (tokens, index) => `<div class="table${tokens[index].meta?.columns > 4 ? ' is-dense' : ''}"><table role="table">\n`;
  md.renderer.rules.table_close = () => '</table></div>\n';
  md.renderer.rules.fence = (tokens, index) => {
    const language = tokens[index].info.trim();
    return `<div class="code"><div class="code-bar"><span>${escape(language || 'text')}</span><button type="button" data-copy>Copy</button></div>` +
      `<pre tabindex="0"><code>${code(tokens[index].content, language)}</code></pre></div>\n`;
  };

  const tokens = md.parse(source, {});
  const Token = tokens[0].constructor;
  const html = (content) => Object.assign(new Token('html_block', '', 0), { content });
  const toc = [];
  const out = [];
  const sections = [{ id: '', heading: '', text: '' }];
  page.title = '';
  page.description = '';

  for (let i = 0; i < tokens.length; i++) {
    const token = tokens[i];
    const next = tokens[i + 1];
    for (const child of token.children ?? []) {
      if (child.type !== 'link_open') continue;
      const link = resolveLink(child.attrGet('href'), page);
      child.attrSet('href', link.href);
      if (link.external) child.attrSet('rel', 'noopener');
    }
    if (token.type === 'heading_open') {
      const text = plain(next.children).trim();
      const id = nextId(text);
      if (token.tag === 'h1' && !page.title) {
        page.title = text;
        i += 2;
        continue;
      }
      page.ids.add(id);
      token.attrSet('id', id);
      next.children.push(Object.assign(new Token('html_inline', '', 0), { content: `<a class="anchor" href="#${id}" aria-label="Link to this section">#</a>` }));
      if (token.tag <= 'h3') toc.push({ id, text, level: token.tag });
      sections.push({ id, heading: text, text: '' });
      out.push(token, next);
      i += 1;
      continue;
    } else if (token.type === 'paragraph_open' && next.children.some((child) => child.type === 'image') && !plain(next.children.filter((child) => child.type !== 'image')).trim()) {
      // An image alone is a figure. Without a link of its own, a click enlarges it.
      const linked = next.children.find((child) => child.type === 'link_open');
      if (linked) resolveInto(linked, page);
      const image = imageHtml(next.children.find((child) => child.type === 'image'), page);
      out.push(html(linked
        ? `<figure><a class="diagram" href="${escape(linked.attrGet('href'))}">${image}</a></figure>\n`
        : `<figure><button type="button" class="diagram" data-zoom aria-label="Enlarge the diagram">${image}</button></figure>\n`));
      sections.at(-1).text += ` ${plain(next.children)}`;
      i += 2;
      continue;
    } else if (token.type === 'table_open') {
      // On a narrow screen each row is a block of its own, and each cell shows the name of its column. The roles keep it a table for screen readers.
      const end = tokens.findIndex((t, index) => index > i && t.type === 'table_close');
      const names = [];
      let column = 0;
      for (let k = i; k < end; k += 1) {
        const { type } = tokens[k];
        if (type === 'tr_open') { column = 0; tokens[k].attrSet('role', 'row'); }
        if (type === 'th_open') { names.push(plain(tokens[k + 1].children)); tokens[k].attrSet('role', 'columnheader'); }
        if (type === 'td_open') { tokens[k].attrSet('role', 'cell'); if (column && names[column]) tokens[k].attrSet('data-label', names[column]); column += 1; }
      }
      token.meta = { columns: names.length };
    } else if (token.type === 'thead_open') {
      const end = tokens.findIndex((t, index) => index > i && t.type === 'thead_close');
      if (!tokens.slice(i, end).some((t) => t.type === 'inline' && t.content.trim())) {
        i = end;
        continue;
      }
    } else if (token.type === 'inline') {
      sections.at(-1).text += ` ${plain(token.children)}`;
      if (!page.description && tokens[i - 1].type === 'paragraph_open' && tokens[i - 1].level === 0) page.description = plain(token.children);
    } else if (token.type === 'fence') {
      sections.at(-1).text += ` ${token.content}`;
    }
    out.push(token);
  }

  page.html = md.renderer.render(out, md.options, {});
  if (/ style="/.test(page.html)) problems.push(`${page.file}: a style in the page, which its security policy blocks`);
  page.toc = toc.map(({ id, text, level }) => `<li class="${level}"><a href="#${id}">${escape(text)}</a></li>`).join('');
  page.description = page.description.replace(/\s+/g, ' ').trim();
  if (page.description.length > 160) page.description = `${page.description.slice(0, 157).replace(/\s+\S*$/, '')} ...`;
  page.sections = sections.map((s) => ({ ...s, text: s.text.replace(/\s+/g, ' ').trim() })).filter((s) => s.text || s.heading);
}

function resolveInto(link, page) {
  const { href, external } = resolveLink(link.attrGet('href'), page);
  link.attrSet('href', href);
  if (external) link.attrSet('rel', 'noopener');
}

// ---- the frame around every page -----------------------------------------------------------------------------------

const searchButton = (extra = '') =>
  `<button type="button" class="search-open${extra}" data-search>${icon('search', 16)}<span>Search the documentation</span><kbd>Ctrl K</kbd></button>`;

const sidebar = (current) => `<aside class="sidebar" id="sidebar">
  <div class="sidebar-head">${searchButton()}<button type="button" class="round sidebar-close" data-menu aria-label="Close the list of pages">${icon('close')}</button></div>
  <nav aria-label="Documentation">
    <a class="nav-link nav-home" href="${BASE}"${current ? '' : ' aria-current="page"'}>Home</a>
${groups.map((group) => `    <p>${group.title}</p>
    <ul>${pages.filter((page) => page.group === group).map((page) => `<li><a class="nav-link" href="${url(page.address)}"${page === current ? ' aria-current="page"' : ''}>${escape(page.label)}</a></li>`).join('')}</ul>`).join('\n')}
  </nav>
</aside>`;

function frame({ title, description, address, current, main, toc = '', index = true }) {
  const full = title === NAME ? `${NAME}: any application in production` : `${title} | ${NAME}`;
  const active = (test) => (test ? ' aria-current="page"' : '');
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'self'; style-src 'self'; font-src 'self'; img-src 'self'; connect-src 'self'; base-uri 'none'; form-action 'none'">
<title>${escape(full)}</title>
<meta name="description" content="${escape(description)}">
${index ? `<link rel="canonical" href="${ORIGIN}${url(address)}">` : '<meta name="robots" content="noindex">'}
<meta property="og:type" content="website">
<meta property="og:site_name" content="${NAME}">
<meta property="og:title" content="${escape(title)}">
<meta property="og:description" content="${escape(description)}">
<meta property="og:image" content="${ORIGIN}${BASE}assets/og.png">
<meta name="twitter:card" content="summary_large_image">
<link rel="icon" href="${BASE}assets/logo.svg" type="image/svg+xml">
<link rel="preload" href="${BASE}assets/archivo.woff2" as="font" type="font/woff2" crossorigin>
<link rel="stylesheet" href="${BASE}assets/site.css">
<script src="${BASE}assets/theme.js"></script>
<script src="${BASE}assets/site.js" defer></script>
</head>
<body data-base="${BASE}">
<a class="skip" href="#content">Skip to the content</a>
<header class="top">
  <a class="brand" href="${BASE}"><svg width="31" height="36" viewBox="8 0 54 62" aria-hidden="true"><path fill="none" stroke="#fff" stroke-width="11" d="M14 61V27a21 21 0 1 1 21 21"/><circle cx="35" cy="27" r="8" fill="#ff5a2b"/></svg><span>${NAME}</span></a>
  <nav aria-label="Main">
    <a href="${url('new-project')}"${active(current?.address === 'new-project')}>Start a project</a>
    <a href="${url('infrastructure')}"${active(current?.address === 'infrastructure')}>Plan the infrastructure</a>
    <a href="${url('first-app')}"${active(current?.group.title.startsWith('Deploy ') || current?.address === 'first-app')}>Deploy</a>
    <a href="${url('production')}"${active(current?.group.title === 'Production in depth')}>Production</a>
    <a href="${url('ai')}"${active(current?.group.title === 'AI features')}>AI features</a>
  </nav>
  <div class="top-end">
    <button type="button" class="round top-search" data-search aria-label="Search the documentation">${icon('search')}</button>
    <button type="button" class="round" data-theme-toggle aria-label="Switch between light and dark">${icon('moon')}${icon('sun')}</button>
    <a class="round" href="${REPO}" aria-label="The repository on GitHub">${github}</a>
  </div>
</header>
<div class="shell">
<div class="mobile-bar"><button type="button" data-menu aria-expanded="false" aria-controls="sidebar">${icon('menu', 18)} All pages</button><span>${escape(title)}</span></div>
${sidebar(current)}
<div class="backdrop" data-menu hidden></div>
<main id="content">
${main}
<footer class="foot"><p>${NAME}, <a href="${REPO}/blob/main/LICENSE">© 2026 László Nemes, PolyForm Shield license</a></p><p><a href="${REPO}/issues">Report a problem</a></p></footer>
</main>
<aside class="toc" aria-label="On this page">${toc ? `<p>On this page</p><ul>${toc}</ul>` : ''}</aside>
</div>
<dialog class="search" aria-label="Search the documentation">
  <div class="search-field">${icon('search', 18)}<input type="search" placeholder="Search the documentation" aria-label="Search the documentation" autocomplete="off" spellcheck="false"><button type="button" data-close>Esc</button></div>
  <p class="search-status" role="status">Type at least two letters.</p>
  <ul class="search-results"></ul>
</dialog>
<dialog class="zoom" aria-label="Diagram"><div class="zoom-bar"><span>Tap or click to enlarge</span><button type="button" class="round" data-close aria-label="Close">${icon('close')}</button></div><div class="zoom-area"></div></dialog>
</body>
</html>
`;
}

function docPage(page) {
  const at = pages.indexOf(page);
  const step = (other, name, side) => (other
    ? `<a class="${side}" href="${url(other.address)}"><small>${side === 'prev' ? icon('left', 14) : ''}${name}${side === 'next' ? icon('right', 14) : ''}</small><span>${escape(other.label)}</span></a>`
    : '<span></span>');
  return frame({
    title: page.file === 'README.md' ? 'Overview' : page.title, description: page.description, address: page.address, current: page, toc: page.toc,
    main: `<nav class="crumbs" aria-label="Breadcrumb"><a href="${BASE}">Home</a><span aria-hidden="true">/</span><span>${page.group.title}</span></nav>
<h1>${escape(page.file === 'README.md' ? 'Overview' : page.title)}</h1>
${page.toc ? `<details class="toc-inline"><summary>On this page</summary><ul>${page.toc}</ul></details>` : ''}
<div class="prose">
${page.html}</div>
<nav class="pager" aria-label="Previous and next page">${step(pages[at - 1], 'Previous', 'prev')}${step(pages[at + 1], 'Next', 'next')}</nav>
<p class="edit"><a href="${REPO}/blob/main/${page.file}">This page on GitHub</a></p>`,
  });
}

function homePage() {
  const ways = [
    ['prepare-app', 'Prepare your application', 'What it needs before a server: a health check, settings, logs'],
    ['by-hand/linux', 'Deploy on Linux', 'Any program, as a systemd service, step by step'],
    ['by-hand/docker', 'Deploy with Docker', 'Build an image, check it, run it on a server'],
    ['by-hand/kubernetes', 'Deploy to Kubernetes', 'Several copies and HTTPS, with ready files'],
    ['by-hand/iis', 'Deploy to IIS', 'ASP.NET Core or a static site, with HTTPS'],
    ['by-hand/windows-service', 'Deploy on Windows', 'Any other program, as a service'],
    ['by-hand/go-live-linux', 'Ready for real users', 'Safe server, alerts, a restored backup, a final check'],
    ['ai', 'With AI features', 'Answers from your own documents (RAG), matching, safe calls to a model'],
    ['ai/coding-agents', 'Built by coding agents', 'An agent writes the code, automatic checks test it, a person approves it'],
    ['new-project', 'All of it, from zero', 'Seven steps from an idea to an application that people use'],
  ];
  const description = 'From an idea to production: deploy on Linux, Windows, Docker or Kubernetes, add AI features that people can trust, and work with coding agents.';
  usedImages.add('docs/diagrams/overview.png');
  const overview = imageHtml({ attrGet: () => 'docs/diagrams/overview.png', content: 'One server or several behind a load balancer, on Linux or Windows, and a Kubernetes cluster: what is installed, how users reach it, and what is the same everywhere' }, { file: 'README.md' });
  return frame({
    title: NAME, description, address: '', current: null,
    main: `<h1>Any application, ready for production</h1>
<p class="lead">You have an application that runs on your computer. These guides bring it onto a server or into a cluster, with HTTPS, backups and updates that can go back. Each step has a file or a script that you can copy. There are also parts for AI features and coding agents.</p>
${searchButton(' is-bar')}
<h2 class="part">What do you want to do?</h2>
<div class="ways">${ways.map(([address, title, text]) => `<a href="${url(address)}"><strong>${title}</strong><span>${text}</span></a>`).join('')}</div>
<h2 class="part">How it works</h2>
<figure><button type="button" class="diagram" data-zoom aria-label="Enlarge the diagram">${overview}</button></figure>
<h2 class="part">All pages</h2>
<div class="cards">${groups.map((group) => `<section class="card${group.pages.length > 6 ? ' is-wide' : ''}"><div class="card-head">${icon(group.icon, 24)}<div><h3>${group.title}</h3><p>${group.lead}</p></div></div>
<ul>${pages.filter((page) => page.group === group).map((page) => `<li><a href="${url(page.address)}">${escape(page.label)}${page.note ? `<small>${escape(page.note)}</small>` : ''}</a></li>`).join('')}</ul></section>`).join('\n')}</div>`,
  });
}

// ---- everything together -------------------------------------------------------------------------------------------

pages.forEach(render);
for (const page of pages) {
  for (const [target, hash, href] of page.anchors) if (!target.ids.has(hash)) problems.push(`${page.file}: ${href} names a heading that does not exist`);
}

fs.rmSync(dist, { recursive: true, force: true });
const write = (file, content) => {
  fs.mkdirSync(path.dirname(path.join(dist, file)), { recursive: true });
  fs.writeFileSync(path.join(dist, file), content);
};
write('index.html', homePage());
for (const page of pages) write(`${page.address}/index.html`, docPage(page));
write('404.html', frame({
  title: 'This page does not exist', description: 'This page does not exist.', address: '', current: null, index: false,
  main: `<h1>This page does not exist</h1><p class="lead">Perhaps it has moved. Search for it, or go to the <a href="${BASE}">start page</a>.</p>${searchButton(' is-bar')}`,
}));
write('search.json', JSON.stringify(pages.flatMap((page) => page.sections.map((s) => ({
  u: url(page.address) + (s.id ? `#${s.id}` : ''), g: page.group.title, p: page.label, h: s.heading, t: s.text,
})))));
write('sitemap.xml', `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n${['', ...pages.map((p) => p.address)].map((a) => `<url><loc>${ORIGIN}${url(a)}</loc></url>`).join('\n')}\n</urlset>\n`);

fs.cpSync(path.join(site, 'assets'), path.join(dist, 'assets'), { recursive: true });
fs.copyFileSync(path.join(site, 'node_modules/@fontsource-variable/archivo/files/archivo-latin-standard-normal.woff2'), path.join(dist, 'assets/archivo.woff2'));
fs.copyFileSync(path.join(site, 'node_modules/@fontsource-variable/archivo/LICENSE'), path.join(dist, 'assets/archivo-LICENSE.txt'));
fs.mkdirSync(path.join(dist, 'diagrams'));
for (const file of usedImages) fs.copyFileSync(path.join(root, file), path.join(dist, 'diagrams', path.basename(file)));

if (problems.length) {
  console.error(problems.map((problem) => `ERROR: ${problem}`).join('\n'));
  process.exit(1);
}
console.log(`${pages.length + 1} pages, ${usedImages.size} diagrams in site/dist`);
