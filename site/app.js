const $ = (id) => document.getElementById(id);
const root = document.documentElement;

/* The demo menu. Sample projects, the app's own wording, and nothing real to delete. */
const NAMES = ['storefront', 'design-system', 'monorepo-old', 'hackathon-2019', 'mobile-app', 'api-gateway', 'docs-site', 'admin-panel', 'checkout', 'landing-v3', 'landing-v2', 'landing-v1', 'crypto-idea', 'blog', 'portfolio-new', 'portfolio-old', 'chat-app', 'tutorial-react', 'tutorial-vue', 'electron-test', 'game-jam', 'recipe-app', 'weather-app', 'cli-tools', 'newsletter', 'untitled', 'untitled-2', 'todo-app', 'todo-app-final', 'todo-app-final-2', 'webpack-demo', 'scraper', 'slack-bot', 'discord-bot', 'playground', 'svelte-try', 'test', 'test2', 'left-pad-fork', 'is-odd-fork'];
const TOTAL = 11.42e9, DISK = 995e9, FREE = 200e9;
const weights = NAMES.map((_, i) => 0.9 ** i);
const scale = TOTAL / weights.reduce((a, b) => a + b);
const fresh = () => NAMES.map((name, i) => ({ name, bytes: weights[i] * scale }));

const state = { projects: fresh(), free: FREE, weekly: false, busy: null };
let spins = 0;

const size = (b, gap = ' ') => b < 1 ? `0${gap}GB` : b < 999.95e6 ? `${(b / 1e6).toFixed(1)}${gap}MB` : `${(b / 1e9).toFixed(2)}${gap}GB`;
const wait = (ms) => new Promise((done) => setTimeout(done, ms));

function render() {
  const { projects, free, weekly, busy } = state;
  const bytes = projects.reduce((sum, p) => sum + p.bytes, 0);
  const empty = projects.length === 0;
  $('amount').textContent = busy ? 'Cleaning…' : size(bytes);
  $('detail').textContent = busy ? `Folder ${busy.at} of ${busy.of}` : empty ? 'No node_modules found' : 'Ready to clean';
  $('status-text').textContent = busy ? `${busy.at}/${busy.of}` : size(bytes, '');
  $('disk').textContent = `${(free / 1e9).toFixed(1)} GB free of ${DISK / 1e9} GB`;
  $('disk-used').style.setProperty('--w', 1 - free / DISK);
  $('disk-clean').style.setProperty('--x', 1 - free / DISK - bytes / DISK);
  $('disk-clean').style.setProperty('--w', bytes / DISK);
  $('status').style.setProperty('--free', free / DISK);
  $('count').hidden = empty;
  $('count').textContent = projects.length;
  for (const id of ['clean', 'projects', 'auto', 'refresh']) $(id).disabled = !!busy;
  if (empty) $('clean').disabled = $('projects').disabled = true;
  $('auto').setAttribute('aria-pressed', weekly);
  $('freq').textContent = weekly ? 'Weekly' : 'Off';
  $('next').hidden = !weekly;
  $('hint').textContent = busy ? 'The real app lists every path before this.' : empty ? 'They always come back. Press refresh.' : 'Go on, clean it. This menu is a demo.';
  $('sub-list').replaceChildren(...projects.map((p) => {
    const li = document.createElement('li'), b = document.createElement('button'), name = document.createElement('span'), amount = document.createElement('span');
    b.type = 'button'; b.className = 'row'; name.textContent = p.name; amount.textContent = size(p.bytes); amount.className = 'badge num';
    b.append(name, amount); b.addEventListener('click', () => clean([p])); li.append(b);
    return li;
  }));
}

function submenu(open) {
  $('sub').hidden = !open;
  $('projects').setAttribute('aria-expanded', open);
}

function menu(open) {
  $('menu').hidden = $('hint').hidden = !open;
  $('status').setAttribute('aria-expanded', open);
  if (!open) submenu(false);
}

async function clean(chosen) {
  if (state.busy) return;
  submenu(false);
  const step = Math.min(500, 3200 / chosen.length);
  for (const [i, p] of chosen.entries()) {
    state.busy = { at: i + 1, of: chosen.length };
    render();
    await wait(step);
    state.projects = state.projects.filter((q) => q !== p);
    state.free += p.bytes;
  }
  state.busy = null;
  render();
  // The clicked row was disabled or removed, so hand focus on unless it already moved.
  if (document.activeElement === document.body) $('refresh').focus({ preventScroll: true });
}

$('status').addEventListener('click', () => menu($('menu').hidden));
$('clean').addEventListener('click', () => clean([...state.projects]));
$('projects').addEventListener('click', () => submenu(root.dataset.input === 'mouse' || $('sub').hidden));
$('refresh').addEventListener('click', () => {
  state.projects = fresh(); state.free = FREE; render();
  // Counting up lets a second click carry the spin on instead of starting it over.
  $('refresh').firstElementChild.style.rotate = `${++spins}turn`;
});
$('quit').addEventListener('click', () => { menu(false); $('status').focus({ preventScroll: true }); });
$('auto').addEventListener('click', () => {
  state.weekly = !state.weekly;
  const day = new Date(Date.now() + 7 * 864e5);
  $('next').textContent = `Next ${day.toLocaleDateString('en-US', { month: 'short', day: 'numeric', year: 'numeric' })} at ${day.toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' })}`;
  render();
});
$('menu').addEventListener('keydown', (e) => {
  if (e.key !== 'Escape') return;
  if (!$('sub').hidden) { submenu(false); $('projects').focus({ preventScroll: true }); return; }
  menu(false); $('status').focus({ preventScroll: true });
});
document.addEventListener('pointerdown', (e) => { if (!e.target.closest('.has-sub')) submenu(false); });

/* With a mouse, things open on hover after a beat. The slower close forgives a diagonal move. */
function follow(parts, show) {
  let timer;
  const after = (ms, open) => (e) => {
    if (e.pointerType !== 'mouse') return;
    root.dataset.input = 'mouse';
    clearTimeout(timer);
    timer = setTimeout(() => show(open), ms);
  };
  for (const part of parts) {
    part.addEventListener('pointerenter', after(100, true));
    part.addEventListener('pointerleave', after(250, false));
  }
}
follow([document.querySelector('.has-sub')], (open) => submenu(open && !$('projects').disabled));

/* Pictures of the install steps, one at a time. */
const peeks = [...document.querySelectorAll('.peek')];
const shotOf = (button) => $(button.getAttribute('aria-controls'));
const unpeek = () => peeks.forEach((button) => peek(button, false));
function peek(button, open) {
  const shot = shotOf(button);
  if (open === !shot.hidden) return;
  if (open) unpeek();
  shot.hidden = !open;
  button.setAttribute('aria-expanded', open);
  if (open) place(shot, button);
}

// Beside the step when there is room, else under or over it, and always on screen.
function place(shot, button) {
  const home = shot.offsetParent.getBoundingClientRect(), word = button.getBoundingClientRect();
  const middle = word.top + word.height / 2, height = shot.offsetHeight, last = innerHeight - height - 12;
  let top = Math.max(12, Math.min(middle - height / 2, last));
  if (shot.offsetLeft >= 0) {
    const step = button.closest('li').getBoundingClientRect();
    top = step.bottom <= last ? step.bottom : step.top - height;
  }
  shot.style.top = `${top - home.top}px`;
  shot.style.transformOrigin = `${word.left + word.width / 2 - home.left - shot.offsetLeft}px ${middle - top}px`;
}

for (const button of peeks) {
  follow([button, shotOf(button)], (open) => peek(button, open));
  button.addEventListener('click', () => peek(button, root.dataset.input === 'mouse' || shotOf(button).hidden));
}
document.addEventListener('pointerdown', (e) => { if (!e.target.closest('.peek')) unpeek(); });
document.addEventListener('keydown', (e) => { if (e.key === 'Escape' || e.key === 'Tab') unpeek(); });

/* The last input decides whether menus and pictures animate. */
document.addEventListener('pointerdown', (e) => { root.dataset.input = e.pointerType; }, true);
document.addEventListener('keydown', () => { root.dataset.input = 'keys'; }, true);

/* Copy buttons */
for (const button of document.querySelectorAll('[data-copy]')) {
  const label = button.getAttribute('aria-label');
  button.addEventListener('click', async () => {
    const code = $(button.dataset.copy);
    try { await navigator.clipboard.writeText(code.textContent); }
    catch { getSelection().selectAllChildren(code); return; }
    button.classList.add('is-done'); button.setAttribute('aria-label', 'Copied');
    await wait(1600);
    button.classList.remove('is-done'); button.setAttribute('aria-label', label);
  });
}

/* Trailer */
$('play').addEventListener('click', (e) => { e.preventDefault(); $('film').showModal(); $('video').play().catch(() => {}); });
$('film-close').addEventListener('click', () => $('film').close());
$('film').addEventListener('click', (e) => { if (e.target === $('film')) $('film').close(); });
$('film').addEventListener('close', () => $('video').pause());

render();
// Two frames on, the first styles are on screen and transitions are safe to switch on.
requestAnimationFrame(() => requestAnimationFrame(() => { root.dataset.ready = ''; }));
