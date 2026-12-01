// The site wears Type's themes. The visitor's own pick is saved; the theme journey borrows the page for a while and gives it back.
import { themes, type Mode, type Swatch } from '../data/site';

const root = document.documentElement;
const KEY_T = 'type-site-theme';
const KEY_M = 'type-site-mode';

export interface ThemeState { id: string; mode: Mode; swatch: Swatch; label: string }
type Listener = (s: ThemeState) => void;
const listeners = new Set<Listener>();

const saved = (): { id: string; mode: Mode } => {
  let id = 'ink', mode: Mode = 'dark';
  try {
    const t = localStorage.getItem(KEY_T), m = localStorage.getItem(KEY_M);
    if (t && themes.some(x => x.id === t)) id = t;
    if (m === 'light' || m === 'dark') mode = m;
  } catch { /* private mode */ }
  return { id, mode };
};

let chosen = saved();
let borrowed = false;

export const current = (): ThemeState => {
  const id = root.dataset.theme || 'ink';
  const mode = (root.dataset.mode as Mode) || 'dark';
  const t = themes.find(x => x.id === id) ?? themes[4];
  return { id: t.id, mode, swatch: t[mode], label: t.label };
};

export const onTheme = (fn: Listener) => { listeners.add(fn); return () => listeners.delete(fn); };

const apply = (id: string, mode: Mode) => {
  if (root.dataset.theme === id && root.dataset.mode === mode) return;
  root.dataset.theme = id;
  root.dataset.mode = mode;
  const s = current();
  const meta = document.querySelector('meta[name="theme-color"]');
  meta?.setAttribute('content', s.swatch.page);
  listeners.forEach(fn => fn(s));
};

/** The visitor chose a theme: apply it, remember it, and reflect it in the controls. */
export const choose = (id: string, mode: Mode = chosen.mode) => {
  chosen = { id, mode };
  try { localStorage.setItem(KEY_T, id); localStorage.setItem(KEY_M, mode); } catch { /* ignore */ }
  borrowed = false;
  root.classList.remove('borrowed');
  apply(id, mode);
  syncControls();
};

/** The theme journey shows a theme without saving it. */
// While borrowed, the colors switch at once and only the page behind fades (html.borrowed): fading every color
// on every theme step restyles the whole page each frame, which stutters while scrolling in WebKit.
export const borrow = (id: string, mode: Mode) => { borrowed = true; root.classList.add('borrowed'); apply(id, mode); };
export const giveBack = () => { if (!borrowed) return; borrowed = false; root.classList.remove('borrowed'); apply(chosen.id, chosen.mode); };

const syncControls = () => {
  const t = themes.find(x => x.id === chosen.id)!;
  document.querySelectorAll<HTMLElement>('[data-theme-name]').forEach(el => { el.textContent = t.label; });
  document.querySelectorAll<HTMLButtonElement>('[data-set-theme]').forEach(b => b.setAttribute('aria-pressed', String(b.dataset.setTheme === chosen.id)));
  document.querySelectorAll<HTMLButtonElement>('[data-mode-toggle]').forEach(b => b.setAttribute('aria-label', `Switch to ${chosen.mode === 'dark' ? 'light' : 'dark'} mode`));
};

export const initThemeControls = () => {
  syncControls();
  const panel = document.querySelector<HTMLElement>('[data-theme-panel]');
  const opener = document.querySelector<HTMLButtonElement>('[data-theme-open]');
  const close = () => { if (!panel || panel.hidden) return; panel.hidden = true; opener?.setAttribute('aria-expanded', 'false'); };
  opener?.setAttribute('aria-expanded', 'false');
  opener?.addEventListener('click', e => {
    e.stopPropagation();
    if (!panel) return;
    panel.hidden = !panel.hidden;
    opener.setAttribute('aria-expanded', String(!panel.hidden));
    if (!panel.hidden) panel.querySelector<HTMLButtonElement>('[aria-pressed="true"]')?.focus({ preventScroll: true });
  });
  document.addEventListener('click', e => { if (panel && !panel.hidden && !panel.contains(e.target as Node)) close(); });
  document.addEventListener('keydown', e => { if (e.key === 'Escape') { close(); opener?.focus({ preventScroll: true }); } });
  document.querySelectorAll<HTMLButtonElement>('[data-set-theme]').forEach(b => b.addEventListener('click', () => choose(b.dataset.setTheme!, chosen.mode)));
  document.querySelectorAll<HTMLButtonElement>('[data-mode-toggle]').forEach(b => b.addEventListener('click', () => choose(chosen.id, chosen.mode === 'dark' ? 'light' : 'dark')));
};

export { themes };
