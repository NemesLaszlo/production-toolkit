// Runs before the page is drawn, so that a dark page does not flash white first.
let theme;
try { theme = localStorage.getItem('ptk-theme'); } catch { /* storage can be switched off */ }
if (theme ? theme === 'dark' : matchMedia('(prefers-color-scheme: dark)').matches) document.documentElement.classList.add('dark');
