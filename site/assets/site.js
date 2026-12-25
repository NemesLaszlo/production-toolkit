// What the pages can do: theme, list of pages on a phone, search, copy, enlarge, and the section that is being read.
const $ = (selector, from = document) => from.querySelector(selector);
const $$ = (selector, from = document) => [...from.querySelectorAll(selector)];

// ---- theme. theme.js sets it before the page is drawn ----
$('[data-theme-toggle]').addEventListener('click', () => {
  const dark = document.documentElement.classList.toggle('dark');
  try { localStorage.setItem('ptk-theme', dark ? 'dark' : 'light'); } catch { /* without storage it lasts for this page */ }
});

// ---- list of pages ----
const sidebar = $('.sidebar');
const backdrop = $('.backdrop');
const menuButton = $('.mobile-bar button');
function menu(open) {
  sidebar.classList.toggle('is-open', open);
  backdrop.hidden = !open;
  menuButton.setAttribute('aria-expanded', open);
  document.body.style.overflow = open ? 'hidden' : '';
  (open ? $('.sidebar-close') : menuButton).focus();
}
$$('[data-menu]').forEach((element) => element.addEventListener('click', () => menu(!sidebar.classList.contains('is-open'))));
const here = $('.sidebar [aria-current]');
if (here && here.offsetTop > sidebar.clientHeight - 80) sidebar.scrollTop = here.offsetTop - sidebar.clientHeight / 2;

// ---- copy ----
$$('[data-copy]').forEach((button) => button.addEventListener('click', async () => {
  try {
    await navigator.clipboard.writeText($('code', button.closest('.code')).textContent);
    button.textContent = 'Copied';
  } catch { button.textContent = 'Not possible here'; }
  setTimeout(() => { button.textContent = 'Copy'; }, 1600);
}));

// ---- dialogs ----
const zoom = $('.zoom');
const search = $('.search');
for (const dialog of [zoom, search]) {
  dialog.addEventListener('click', (event) => { if (event.target === dialog || event.target.closest('[data-close]')) dialog.close(); });
}
$$('[data-zoom]').forEach((button) => button.addEventListener('click', () => {
  const image = $('img', button).cloneNode();
  image.tabIndex = 0;
  $('.zoom-area', zoom).replaceChildren(image);
  zoom.classList.remove('is-large');
  zoom.showModal();
}));
// The whole diagram first. A click makes it large, with the place under the finger in the middle.
$('.zoom-area').addEventListener('keydown', (event) => {
  if (event.target.tagName !== 'IMG' || !['Enter', ' '].includes(event.key)) return;
  event.preventDefault();
  const { left, top, width, height } = event.target.getBoundingClientRect();
  event.target.dispatchEvent(new MouseEvent('click', { bubbles: true, clientX: left + width / 2, clientY: top + height / 2 }));
});
$('.zoom-area').addEventListener('click', ({ target: image, currentTarget: area, clientX, clientY }) => {
  if (image === area) return zoom.close();
  const before = image.getBoundingClientRect();
  const [x, y] = [(clientX - before.left) / before.width, (clientY - before.top) / before.height];
  image.style.width = zoom.classList.toggle('is-large') ? `${Math.max(before.width * 2.2, 900)}px` : '';
  const [after, frame] = [image.getBoundingClientRect(), area.getBoundingClientRect()];
  area.scrollBy(after.left + x * after.width - frame.left - area.clientWidth / 2, after.top + y * after.height - frame.top - area.clientHeight / 2);
});

// ---- the section that is being read ----
const tocLinks = $$('.toc a, .toc-inline a');
const headings = $$('.prose h2[id], .prose h3[id]');
if (tocLinks.length) {
  const mark = () => {
    const current = headings.findLast((heading) => heading.getBoundingClientRect().top < 130) ?? headings[0];
    tocLinks.forEach((link) => link.classList.toggle('is-active', link.hash === `#${current.id}`));
  };
  addEventListener('scroll', mark, { passive: true });
  mark();
}

// ---- search. The index is loaded when somebody opens it for the first time ----
const input = $('input', search);
const status = $('.search-status', search);
const results = $('.search-results', search);
let index;
let active = 0;

const words = () => input.value.toLowerCase().split(/\s+/).filter((word) => word.length > 1);

function find(terms) {
  const phrase = terms.join(' ');
  const hits = [];
  for (const entry of index) {
    let score = 0;
    for (const term of terms) {
      const points = (entry.page.includes(term) ? 6 : 0) + (entry.heading.includes(term) ? 8 : 0) + (entry.text.includes(term) ? 2 : 0);
      if (!points) { score = 0; break; }
      score += points;
    }
    if (!score) continue;
    if (terms.length > 1 && (entry.text.includes(phrase) || entry.heading.includes(phrase))) score += 10;
    if (!entry.h) score += 1;
    hits.push({ entry, score });
  }
  return hits.sort((a, b) => b.score - a.score).slice(0, 14);
}

/** The text around the first word that was found, with all of them marked. Only text, never HTML. */
function excerpt(entry, terms) {
  const first = Math.min(...terms.map((term) => entry.text.indexOf(term)).filter((at) => at >= 0), entry.t.length);
  const start = first === entry.t.length ? 0 : Math.max(0, first - 50);
  let part = entry.t.slice(start, start + 170);
  if (start) part = part.replace(/^\S*\s/, '');
  if (start + 170 < entry.t.length) part = `${part.replace(/\s\S*$/, '')} ...`;
  const line = document.createElement('p');
  if (start) line.append('... ');
  const pattern = new RegExp(`(${terms.map((term) => term.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('|')})`, 'gi');
  part.split(pattern).forEach((piece, position) => {
    if (position % 2) line.append(Object.assign(document.createElement('mark'), { textContent: piece }));
    else line.append(piece);
  });
  return line;
}

function select(position) {
  const links = $$('a', results);
  if (!links.length) return;
  active = Math.max(0, Math.min(position, links.length - 1));
  links.forEach((link, i) => link.classList.toggle('is-active', i === active));
  links[active].scrollIntoView({ block: 'nearest' });
}

function show() {
  const terms = words();
  results.replaceChildren();
  if (!index) return;
  const hits = terms.length ? find(terms) : [];
  status.textContent = !terms.length ? 'Type at least two letters.' : hits.length ? '' : 'Nothing was found. Try a shorter or another word.';
  for (const { entry } of hits) {
    const link = Object.assign(document.createElement('a'), { href: entry.u });
    const where = document.createElement('b');
    where.append(entry.p);
    if (entry.h) where.append(Object.assign(document.createElement('span'), { textContent: ` › ${entry.h}` }));
    where.append(Object.assign(document.createElement('small'), { textContent: `  ${entry.g}` }));
    link.append(where, excerpt(entry, terms));
    link.addEventListener('click', () => search.close());
    const item = document.createElement('li');
    item.append(link);
    results.append(item);
  }
  select(0);
}

async function openSearch() {
  if (search.open) return;
  if (sidebar.classList.contains('is-open')) menu(false);
  search.showModal();
  input.select();
  if (index) return;
  status.textContent = 'Loading ...';
  try {
    const response = await fetch(`${document.body.dataset.base}search.json`);
    if (!response.ok) throw new Error(response.status);
    index = (await response.json()).map((entry) => ({ ...entry, page: `${entry.p} ${entry.g}`.toLowerCase(), heading: entry.h.toLowerCase(), text: entry.t.toLowerCase() }));
    show();
  } catch { status.textContent = 'The search could not be loaded. Load the page again.'; }
}

$$('[data-search]').forEach((button) => button.addEventListener('click', openSearch));
input.addEventListener('input', show);
input.addEventListener('keydown', (event) => {
  if (event.key === 'ArrowDown') select(active + 1);
  else if (event.key === 'ArrowUp') select(active - 1);
  else if (event.key === 'Enter') $('a.is-active', results)?.click();
  else if (event.key === 'Escape') search.close(); // a search field would only empty itself
  else return;
  event.preventDefault();
});
addEventListener('keydown', (event) => {
  const typing = event.target.closest?.('input, textarea');
  if ((event.key.toLowerCase() === 'k' && (event.ctrlKey || event.metaKey)) || (event.key === '/' && !typing)) {
    event.preventDefault();
    openSearch();
  } else if (event.key === 'Escape' && sidebar.classList.contains('is-open')) menu(false);
});
