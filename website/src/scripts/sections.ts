// Scroll choreography for each section of the page.
import { gsap } from 'gsap';
import { ScrollTrigger } from 'gsap/ScrollTrigger';
import { themes, borrow, giveBack } from './theme';
import { play } from './sound';
import { scrambleTo, EASE, EASE_UI } from './text';
import type { Mode } from '../data/site';

const $ = <T extends Element = HTMLElement>(s: string, r: ParentNode = document) => r.querySelector<T>(s);
const $$ = <T extends Element = HTMLElement>(s: string, r: ParentNode = document) => Array.from(r.querySelectorAll<T>(s));
const clamp = (v: number, a = 0, b = 1) => Math.min(b, Math.max(a, v));

/* ---------------- Theme journey ---------------- */
export interface JourneyState { index: number; from: string; to: string; mix: number; active: boolean }
export const journey: JourneyState = { index: 0, from: 'plain-light', to: 'plain-light', mix: 0, active: false };
export const journeyStates = themes.flatMap(t => (['light', 'dark'] as Mode[]).map(m => ({ id: t.id, mode: m, key: `${t.id}-${m}` })));

export const initThemes = (glOn: () => boolean) => {
  const section = $('[data-stage="themes"]');
  if (!section) return;
  const names = $$('[data-theme-name-item]');
  const rail = $$('.theme-rail i');
  const note = $('[data-mode-note]');
  const fallback = $<HTMLImageElement>('[data-gl-window="themes"] .gl-fallback');
  const n = journeyStates.length;
  let shown = -1;
  let nameShown = -1;
  const showName = (i: number) => {
    if (i === nameShown) return;
    const dir = i > nameShown ? 1 : -1;
    const old = names[nameShown];
    if (old) gsap.to(old, { yPercent: -60 * dir, opacity: 0, rotate: -4 * dir, duration: 0.5, ease: EASE_UI, overwrite: true });
    const el = names[i];
    gsap.fromTo(el, { yPercent: 70 * dir, opacity: 0, rotate: 6 * dir }, { yPercent: 0, opacity: 1, rotate: 0, duration: 0.9, ease: EASE, overwrite: true });
    nameShown = i;
  };
  ScrollTrigger.create({
    trigger: section, start: 'top top', end: 'bottom bottom',
    onUpdate: st => {
      // Each of the 16 looks holds for most of its slot, then dissolves into the next.
      const s = clamp(st.progress) * n;
      const i = Math.min(n - 1, Math.floor(s));
      const local = s - i;
      const mix = i < n - 1 ? clamp((local - 0.55) / 0.4) : 0;
      journey.index = i; journey.from = journeyStates[i].key; journey.to = journeyStates[Math.min(n - 1, i + 1)].key; journey.mix = mix;
      const look = mix > 0.5 ? Math.min(n - 1, i + 1) : i;
      if (look !== shown) {
        shown = look;
        const st8 = journeyStates[look];
        if (journey.active) borrow(st8.id, st8.mode);
        if (note) note.textContent = st8.mode === 'light' ? 'Light' : 'Dark';
        showName(Math.floor(look / 2));
        if (!glOn() && fallback) {
          // Decode the next look before swapping it in, so the swap never stalls the scroll.
          const url = `/media/themes/${st8.key}-1200.webp`, want = look;
          const img = new Image(); img.src = url;
          img.decode().catch(() => {}).then(() => { if (shown === want) { fallback.srcset = ''; fallback.src = url; } });
        }
        play('key', { gain: 0.5 });
      }
      rail.forEach((r, k) => r.style.setProperty('--p', String(clamp(s / 2 - k))));
    },
    onToggle: st => {
      journey.active = st.isActive;
      if (st.isActive) { const st8 = journeyStates[shown < 0 ? 0 : shown]; borrow(st8.id, st8.mode); }
      else giveBack();
    },
  });
  showName(0);
};

/* ---------------- Outline: fold, zoom, move ---------------- */
export const initOutline = (reduced: boolean) => {
  const stage = $('[data-stage="structure"]');
  const page = $('[data-outline]');
  if (!stage || !page) return;
  const steps = $$('[data-steps] li');
  const sections = $$('[data-o-section]', page);
  const bodies = sections.map(s => $('.o-body', s)!);
  const title = $('[data-o-title]', page)!;
  const crumbs = $('[data-crumbs]', page)!;
  const shot = $<HTMLImageElement>('[data-outline-shot]');
  const p1 = $('[data-o-p="2-0"]', page)!;
  const p2 = $('[data-o-p="2-1"]', page)!;
  const shots = ['outline-fold', 'outline-zoom', 'outline-inspector'];
  let step = -1;
  const setStep = (i: number) => {
    if (i === step) return;
    step = i;
    steps.forEach((li, k) => li.classList.toggle('is-active', k === i));
    if (shot) {
      gsap.to(shot, { opacity: 0, y: 12, duration: 0.25, ease: EASE_UI, onComplete: () => {
        shot.srcset = `/media/shots/${shots[i]}-1200.webp 1200w, /media/shots/${shots[i]}.webp 2400w`;
        shot.src = `/media/shots/${shots[i]}-1200.webp`;
        gsap.to(shot, { opacity: 1, y: 0, duration: 0.6, ease: EASE });
      } });
    }
  };
  if (reduced) { setStep(0); return; }

  const tl = gsap.timeline({ defaults: { ease: 'power3.inOut', duration: 1 } });
  // Fold the first two sections.
  tl.addLabel('fold')
    .to(bodies[0], { height: 0, opacity: 0, onStart: () => sections[0].classList.add('is-folded'), onReverseComplete: () => sections[0].classList.remove('is-folded') }, 0.2)
    .to(bodies[1], { height: 0, opacity: 0, onStart: () => sections[1].classList.add('is-folded'), onReverseComplete: () => sections[1].classList.remove('is-folded') }, 0.45)
    // Zoom into the third: everything else steps away, the section grows, breadcrumbs arrive.
    .addLabel('zoom', 1.8)
    .to([title, sections[0], sections[1]], { opacity: 0, y: -30, height: 0, marginTop: 0, marginBottom: 0, stagger: 0.06, duration: 0.9 }, 'zoom')
    .fromTo(crumbs, { opacity: 0, y: -8 }, { opacity: 1, y: 0, duration: 0.6 }, 'zoom+=0.4')
    .to(sections[2], { scale: 1.08, width: '92%', transformOrigin: '0% 0%', y: 18, duration: 1.1 }, 'zoom')
    // Move a paragraph up, as one edit.
    .addLabel('move', 3.6)
    .to(p2, { '--wash': 1, duration: 0.3 }, 'move')
    .to(p2, { y: () => -(p1.offsetHeight + 10), duration: 0.9 }, 'move+=0.1')
    .to(p1, { y: () => p2.offsetHeight + 10, duration: 0.9 }, 'move+=0.1')
    .to(p2, { '--wash': 0, duration: 0.5 }, 'move+=1.1')
    .to({}, { duration: 0.6 });

  const mm = gsap.matchMedia();
  mm.add('(min-width: 1081px)', () => {
    ScrollTrigger.create({ trigger: stage, start: 'top top', end: 'bottom bottom', scrub: true, animation: tl,
      onUpdate: st => setStep(st.progress < 0.36 ? 0 : st.progress < 0.68 ? 1 : 2) });
  });
  mm.add('(max-width: 1080px)', () => {
    ScrollTrigger.create({ trigger: page, start: 'top 75%', end: 'bottom 10%', scrub: true, animation: tl,
      onUpdate: st => setStep(st.progress < 0.36 ? 0 : st.progress < 0.68 ? 1 : 2) });
  });
  setStep(0);
};

/* ---------------- Boards: the list lifts into columns ---------------- */
export const initBoard = (reduced: boolean) => {
  const wrap = $('[data-board]');
  if (!wrap || reduced) return;
  const lines = $$('[data-src-line]', wrap);
  const cards = $$('[data-board-card]', wrap);
  const heads = $$('[data-board-col]', wrap);
  // Which source line feeds each card and column header.
  const lineFor = new Map<HTMLElement, HTMLElement>();
  let li = 1;
  heads.forEach((h, ci) => {
    lineFor.set(h, lines[li++]);
    cards.filter(c => c.dataset.boardCard!.startsWith(`${ci}-`)).forEach(c => lineFor.set(c, lines[li++]));
  });
  const pieces = [...heads, ...cards].sort((a, b) => lines.indexOf(lineFor.get(a)!) - lines.indexOf(lineFor.get(b)!));
  const delta = (el: HTMLElement) => {
    const a = lineFor.get(el)!.getBoundingClientRect();
    const b = el.getBoundingClientRect();
    return { x: a.left - b.left + 18, y: a.top + a.height / 2 - (b.top + b.height / 2) };
  };
  const tl = gsap.timeline();
  pieces.forEach((el, i) => {
    tl.fromTo(el, {
      x: () => delta(el).x, y: () => delta(el).y, rotate: () => (i % 2 ? -6 : 5), opacity: 0, scale: 0.86,
    }, { x: 0, y: 0, rotate: 0, opacity: 1, scale: 1, ease: 'power3.out', duration: 1 }, i * 0.11);
    tl.to(lineFor.get(el)!, { color: 'var(--accent)', duration: 0.2, yoyo: true, repeat: 1 }, i * 0.11);
  });
  ScrollTrigger.create({ trigger: wrap, start: 'top 82%', end: 'top 22%', scrub: true, animation: tl, invalidateOnRefresh: true });

  // Every so often a card is dragged to the next column, the way you'd do it in the app.
  const card = $('[data-board-card="1-1"]', wrap);
  const target = $$('.board-col', wrap)[2];
  if (!card || !target) return;
  let timer = 0;
  const drag = () => {
    if (!ScrollTrigger.isInViewport(wrap, 0.4)) { timer = window.setTimeout(drag, 1500); return; }
    const home = card.parentElement!;
    const goingRight = home !== target;
    const dest = goingRight ? target : $$('.board-col', wrap)[1];
    const first = card.getBoundingClientRect();
    const after = goingRight ? $('h4', dest)!.nextSibling : null;
    dest.insertBefore(card, after ?? dest.children[1] ?? null);
    const last = card.getBoundingClientRect();
    gsap.fromTo(card, { x: first.left - last.left, y: first.top - last.top, rotate: 0, scale: 1 },
      { keyframes: [{ scale: 1.06, rotate: goingRight ? 3 : -3, boxShadow: '0 24px 40px -18px rgb(0 0 0 / .5)', duration: 0.25, ease: EASE_UI },
        { x: 0, y: 0, duration: 0.8, ease: EASE }, { scale: 1, rotate: 0, boxShadow: '0 0 0 0 rgb(0 0 0 / 0)', duration: 0.3, ease: EASE_UI }] });
    play('key', { gain: 0.5 });
    timer = window.setTimeout(drag, 3400);
  };
  ScrollTrigger.create({ trigger: wrap, start: 'top 50%', once: true, onEnter: () => { timer = window.setTimeout(drag, 2600); } });
  void timer;
};

/* ---------------- Diagrams: flowchart → mind map → timeline ---------------- */
type NodeL = { x: number; y: number; w: number; h: number; r: number; label: string };
const layouts: { name: string; code: string; nodes: NodeL[]; edges: ([number, number] | null)[]; axis: number }[] = [
  {
    name: 'Flowchart',
    code: 'flowchart TD\n  A[Idea] --> B[Outline]\n  B --> C[Draft]\n  C --> D{Ready?}\n  D -- no --> E[Revise]\n  E --> C\n  D -- yes --> F[Publish]',
    nodes: [
      { x: 400, y: 52, w: 140, h: 50, r: 10, label: 'Idea' },
      { x: 400, y: 150, w: 140, h: 50, r: 10, label: 'Outline' },
      { x: 400, y: 248, w: 140, h: 50, r: 10, label: 'Draft' },
      { x: 400, y: 350, w: 120, h: 64, r: 6, label: 'Ready?' },
      { x: 620, y: 248, w: 140, h: 50, r: 10, label: 'Revise' },
      { x: 400, y: 466, w: 150, h: 50, r: 25, label: 'Publish' },
    ],
    edges: [[0, 1], [1, 2], [2, 3], [3, 4], [4, 2], [3, 5]],
    axis: 0,
  },
  {
    name: 'Mind map',
    code: 'mindmap\n  root((The Lighthouse))\n    Iris\n    The storm\n    The letter\n    Ships\n    Logbook',
    nodes: [
      { x: 400, y: 260, w: 190, h: 76, r: 38, label: 'The Lighthouse' },
      { x: 175, y: 120, w: 120, h: 46, r: 23, label: 'Iris' },
      { x: 625, y: 120, w: 150, h: 46, r: 23, label: 'The storm' },
      { x: 150, y: 400, w: 150, h: 46, r: 23, label: 'The letter' },
      { x: 650, y: 400, w: 120, h: 46, r: 23, label: 'Ships' },
      { x: 400, y: 470, w: 140, h: 46, r: 23, label: 'Logbook' },
    ],
    edges: [[0, 1], [0, 2], [0, 3], [0, 4], [0, 5], null],
    axis: 0,
  },
  {
    name: 'Timeline',
    code: 'timeline\n  title A writing year\n  Jan : Idea\n  Mar : Outline\n  May : Draft\n  Jul : Edit\n  Sep : Proof\n  Nov : Publish',
    nodes: [
      { x: 85, y: 190, w: 110, h: 46, r: 8, label: 'Jan · Idea' },
      { x: 211, y: 330, w: 116, h: 46, r: 8, label: 'Mar · Outline' },
      { x: 337, y: 190, w: 110, h: 46, r: 8, label: 'May · Draft' },
      { x: 463, y: 330, w: 110, h: 46, r: 8, label: 'Jul · Edit' },
      { x: 589, y: 190, w: 110, h: 46, r: 8, label: 'Sep · Proof' },
      { x: 715, y: 330, w: 120, h: 46, r: 8, label: 'Nov · Publish' },
    ],
    edges: [null, null, null, null, null, null],
    axis: 1,
  },
];
const SVGNS = 'http://www.w3.org/2000/svg';

export const initDiagrams = (reduced: boolean) => {
  const stage = $('[data-stage="diagrams"]');
  const svg = $<SVGSVGElement>('[data-dia]');
  const code = $('[data-dia-code]');
  if (!stage || !svg || !code) return;
  const gE = $('[data-dia-edges]', svg)!, gN = $('[data-dia-nodes]', svg)!, gX = $('[data-dia-extra]', svg)!;
  const tabs = $$('[data-dia-tab]');
  const mk = <K extends keyof SVGElementTagNameMap>(tag: K, attrs: Record<string, string | number> = {}, parent?: Element) => {
    const el = document.createElementNS(SVGNS, tag);
    Object.entries(attrs).forEach(([k, v]) => el.setAttribute(k, String(v)));
    parent?.appendChild(el);
    return el;
  };
  const edges = layouts[0].edges.map(() => mk('path', { class: 'edge', 'marker-end': 'url(#dia-arrow)' }, gE));
  const defs = mk('defs', {}, svg);
  const marker = mk('marker', { id: 'dia-arrow', viewBox: '0 0 10 10', refX: 9, refY: 5, markerWidth: 7, markerHeight: 7, orient: 'auto-start-reverse' }, defs);
  mk('path', { d: 'M0,1 L9,5 L0,9 z', fill: 'var(--muted)' }, marker);
  const nodes = layouts[0].nodes.map(() => {
    const g = mk('g', { class: 'node' }, gN);
    const rect = mk('rect', {}, g);
    const text = mk('text', {}, g);
    return { g, rect, text };
  });
  const axis = mk('line', { class: 'axis', x1: 40, x2: 760, y1: 260, y2: 260 }, gX);
  const ticks = layouts[2].nodes.map(n => mk('line', { class: 'tick', x1: n.x, x2: n.x, y1: 260, y2: n.y > 260 ? n.y - 23 : n.y + 23 }, gX));
  const dots = layouts[2].nodes.map(n => mk('circle', { cx: n.x, cy: 260, r: 6, fill: 'var(--accent)' }, gX));

  const lerp = (a: number, b: number, t: number) => a + (b - a) * t;
  const ease = (t: number) => t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2;
  const anchor = (n: { x: number; y: number; w: number; h: number }, toward: { x: number; y: number }) => {
    const dx = toward.x - n.x, dy = toward.y - n.y;
    const sx = Math.abs(dx) / (n.w / 2 + 6), sy = Math.abs(dy) / (n.h / 2 + 6);
    const s = Math.max(sx, sy) || 1;
    return { x: n.x + dx / s, y: n.y + dy / s };
  };
  const edgePath = (L: NodeL[], e: [number, number] | null, i: number, fallback: NodeL[]) => {
    if (!e) { const n = fallback[Math.min(i, fallback.length - 1)]; return [n.x, n.y, n.x, n.y, n.x, n.y, n.x, n.y]; }
    const a = L[e[0]], b = L[e[1]];
    const p = anchor(a, b), q = anchor(b, a);
    return [p.x, p.y, lerp(p.x, q.x, 0.33), lerp(p.y, q.y, 0.33), lerp(p.x, q.x, 0.66), lerp(p.y, q.y, 0.66), q.x, q.y];
  };
  let lastLabelState = -1;
  let typed = -1;
  const typeCode = (i: number) => {
    if (i === typed) return;
    typed = i;
    const src = layouts[i].code;
    const html = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/^(\w+)/, '<span class="k">$1</span>') + '<span class="c"></span>';
    gsap.killTweensOf(code);
    if (reduced) { code.innerHTML = html(src); return; }
    const o = { n: 0 };
    gsap.to(o, { n: src.length, duration: Math.min(1.4, src.length / 90), ease: 'none', onUpdate: () => { code.innerHTML = html(src.slice(0, Math.round(o.n))); } });
    tabs.forEach((t, k) => t.classList.toggle('is-active', k === i));
  };
  const draw = (s: number) => {
    const i = Math.min(1, Math.floor(s));
    const t = ease(clamp(s - i));
    const A = layouts[i], B = layouts[i + 1];
    nodes.forEach((n, k) => {
      const a = A.nodes[k], b = B.nodes[k];
      const x = lerp(a.x, b.x, t), y = lerp(a.y, b.y, t), w = lerp(a.w, b.w, t), h = lerp(a.h, b.h, t), r = lerp(a.r, b.r, t);
      n.rect.setAttribute('x', String(x - w / 2)); n.rect.setAttribute('y', String(y - h / 2));
      n.rect.setAttribute('width', String(w)); n.rect.setAttribute('height', String(h)); n.rect.setAttribute('rx', String(r));
      n.text.setAttribute('x', String(x)); n.text.setAttribute('y', String(y));
      const label = t < 0.5 ? a.label : b.label;
      n.text.textContent = label;
      n.text.style.opacity = String(Math.abs(t - 0.5) * 2 * 0.9 + 0.1);
    });
    const LA = A.nodes, LB = B.nodes;
    edges.forEach((p, k) => {
      const ea = edgePath(LA, A.edges[k], k, LA), eb = edgePath(LB, B.edges[k], k, LB);
      const v = ea.map((n, j) => lerp(n, eb[j], t));
      p.setAttribute('d', `M${v[0]},${v[1]} C${v[2]},${v[3]} ${v[4]},${v[5]} ${v[6]},${v[7]}`);
      const on = lerp(A.edges[k] ? 1 : 0, B.edges[k] ? 1 : 0, t);
      p.style.opacity = String(on);
    });
    const ax = lerp(A.axis, B.axis, t);
    axis.style.opacity = String(ax);
    axis.setAttribute('x2', String(lerp(40, 760, ax)));
    ticks.forEach(l => { l.style.opacity = String(ax); });
    dots.forEach(d => { d.style.opacity = String(ax); d.setAttribute('r', String(6 * ax)); });
    const state = Math.round(s);
    if (state !== lastLabelState) { lastLabelState = state; typeCode(state); tabs.forEach((tb, k) => tb.classList.toggle('is-active', k === state)); }
  };
  draw(0);
  if (reduced) return;
  // Hold each diagram for a while, morph between them in between.
  const map = (p: number) => p < 0.22 ? 0 : p < 0.45 ? (p - 0.22) / 0.23 : p < 0.6 ? 1 : p < 0.83 ? 1 + (p - 0.6) / 0.23 : 2;
  const state = { p: 0 };
  const render = () => draw(map(state.p));
  const mm = gsap.matchMedia();
  mm.add('(min-width: 1081px)', () => {
    ScrollTrigger.create({ trigger: stage, start: 'top top', end: 'bottom bottom', onUpdate: st => gsap.to(state, { p: st.progress, duration: 0.5, ease: 'power2.out', onUpdate: render, overwrite: true }) });
  });
  mm.add('(max-width: 1080px)', () => {
    ScrollTrigger.create({ trigger: svg, start: 'top 80%', end: 'bottom 10%', onUpdate: st => gsap.to(state, { p: st.progress, duration: 0.5, ease: 'power2.out', onUpdate: render, overwrite: true }) });
  });
};

/* ---------------- Open Quickly ---------------- */
export const initQuickly = (reduced: boolean) => {
  const wrap = $('[data-quickly]');
  if (!wrap) return;
  const input = $<HTMLInputElement>('[data-quickly-input]', wrap)!;
  const list = $('[data-quickly-results]', wrap)!;
  const pages: { title: string; notebook: string }[] = JSON.parse($('[data-pages]', wrap)!.textContent || '[]');
  let active = 0;
  let results: { title: string; notebook: string; marks: number[] }[] = [];
  const fuzzy = (q: string, s: string) => {
    if (!q) return { score: 0, marks: [] as number[] };
    const lower = s.toLowerCase();
    const marks: number[] = [];
    let at = 0, score = 0, prevIdx = -2;
    for (const ch of q.toLowerCase()) {
      if (ch === ' ') continue;
      const idx = lower.indexOf(ch, at);
      if (idx < 0) return null;
      score += idx === prevIdx + 1 ? 3 : idx === 0 || lower[idx - 1] === ' ' ? 2 : 1;
      marks.push(idx); prevIdx = idx; at = idx + 1;
    }
    return { score: score - s.length * 0.01, marks };
  };
  const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;');
  const renderList = () => {
    const q = input.value.trim();
    results = pages.map(p => ({ p, m: fuzzy(q, p.title) })).filter(x => x.m).sort((a, b) => b.m!.score - a.m!.score).slice(0, 6).map(x => ({ ...x.p, marks: x.m!.marks }));
    active = Math.min(active, Math.max(0, results.length - 1));
    list.innerHTML = results.length ? results.map((r, i) => `<li role="option" aria-selected="${i === active}" class="${i === active ? 'is-active' : ''}" data-i="${i}"><span aria-hidden="true">▤</span><span>${r.title.split('').map((c, j) => r.marks.includes(j) ? `<mark>${esc(c)}</mark>` : esc(c)).join('')}</span><span class="nb">${esc(r.notebook)}</span><span class="ret" aria-hidden="true">↩</span></li>`).join('')
      : '<li class="empty">No pages match. Type creates one when you press Return.</li>';
  };
  input.addEventListener('input', () => { active = 0; renderList(); });
  input.addEventListener('keydown', e => {
    stopDemo();
    if (e.key === 'ArrowDown') { active = Math.min(results.length - 1, active + 1); renderList(); e.preventDefault(); }
    else if (e.key === 'ArrowUp') { active = Math.max(0, active - 1); renderList(); e.preventDefault(); }
    else if (e.key === 'Enter') { const li = list.children[active] as HTMLElement | undefined; if (li) gsap.fromTo(li, { scale: 0.97 }, { scale: 1, duration: 0.5, ease: 'elastic.out(1, 0.5)' }); play('returnKey'); e.preventDefault(); return; }
    if (e.key.length === 1) play(e.key === ' ' ? 'space' : 'key'); else if (e.key === 'Backspace') play('delete');
  });
  list.addEventListener('pointermove', e => {
    const li = (e.target as HTMLElement).closest<HTMLElement>('li[data-i]');
    if (li && Number(li.dataset.i) !== active) { active = Number(li.dataset.i); renderList(); }
  });
  renderList();

  // Plays a search by itself until the visitor clicks in.
  let demoTimer = 0;
  let demoStopped = reduced;
  function stopDemo() { demoStopped = true; clearTimeout(demoTimer); }
  input.addEventListener('pointerdown', stopDemo);
  input.addEventListener('focus', stopDemo);
  const queries = ['keep', 'rain', 'walk', 'map'];
  let qi = 0;
  const runDemo = () => {
    if (demoStopped) return;
    const q = queries[qi++ % queries.length];
    let k = 0;
    input.value = '';
    renderList();
    const typeNext = () => {
      if (demoStopped) return;
      if (k < q.length) { input.value += q[k++]; active = 0; renderList(); play('key', { gain: 0.5 }); demoTimer = window.setTimeout(typeNext, 120 + Math.random() * 90); return; }
      demoTimer = window.setTimeout(() => { if (results.length > 1) { active = 1; renderList(); } demoTimer = window.setTimeout(runDemo, 1500); }, 900);
    };
    typeNext();
  };
  ScrollTrigger.create({ trigger: wrap, start: 'top 75%', end: 'bottom top', onToggle: st => { if (st.isActive && !demoStopped) { clearTimeout(demoTimer); runDemo(); } else clearTimeout(demoTimer); } });
};

/* ---------------- Fonts ---------------- */
export const initFonts = (reduced: boolean) => {
  const text = $('[data-specimen-text]');
  const buttons = $$<HTMLButtonElement>('[data-font]');
  if (!text) return;
  let auto = !reduced;
  let i = 0;
  const set = (font: string) => {
    buttons.forEach(b => b.setAttribute('aria-checked', String(b.dataset.font === font)));
    if (reduced) { text.dataset.font = font; return; }
    gsap.timeline()
      .to(text, { opacity: 0, y: -14, filter: 'blur(6px)', duration: 0.25, ease: EASE_UI })
      .add(() => { text.dataset.font = font; })
      .fromTo(text, { opacity: 0, y: 18, filter: 'blur(6px)' }, { opacity: 1, y: 0, filter: 'blur(0px)', duration: 0.7, ease: EASE });
  };
  buttons.forEach(b => b.addEventListener('click', () => { auto = false; set(b.dataset.font!); }));
  let timer = 0;
  const cycle = () => { if (!auto) return; i = (i + 1) % buttons.length; set(buttons[i].dataset.font!); timer = window.setTimeout(cycle, 2200); };
  ScrollTrigger.create({ trigger: text, start: 'top 80%', end: 'bottom 10%', onToggle: st => { clearTimeout(timer); if (st.isActive && auto) timer = window.setTimeout(cycle, 1600); } });

  // The deck of font screenshots fans out as it scrolls by.
  const deck = $('[data-deck]');
  if (!deck || reduced) return;
  const cards = $$('.deck-card', deck);
  const tl = gsap.timeline();
  cards.forEach((c, k) => {
    const off = k - (cards.length - 1) / 2;
    tl.fromTo(c, { xPercent: -50, x: 0, y: 60, rotate: 0, rotateX: 24 }, { xPercent: -50, x: () => off * Math.min(innerWidth * 0.15, 220), y: Math.abs(off) * 26, rotate: off * 5, rotateX: 0, ease: 'power2.out', duration: 1 }, 0);
  });
  ScrollTrigger.create({ trigger: deck, start: 'top 90%', end: 'center 45%', scrub: true, animation: tl, invalidateOnRefresh: true });
  cards.forEach(c => {
    c.addEventListener('pointerenter', () => gsap.to(c, { y: '-=24', scale: 1.04, zIndex: 5, duration: 0.5, ease: EASE }));
    c.addEventListener('pointerleave', () => gsap.to(c, { y: '+=24', scale: 1, zIndex: 0, duration: 0.6, ease: EASE }));
  });
};

/* ---------------- Files: the page flips to its Markdown ---------------- */
export const initFlip = (reduced: boolean) => {
  const wrap = $('[data-flip]');
  if (!wrap) return;
  const card = $('.flip-card', wrap)!;
  const label = $('[data-flip-label]', wrap)!;
  const toggleBtn = $<HTMLButtonElement>('[data-flip-toggle]', wrap);
  const back = $('.flip-back', wrap)!;
  const front = $('.flip-front', wrap)!;
  let flipped = false;
  const flip = (to = !flipped) => {
    flipped = to;
    back.setAttribute('aria-hidden', String(!to));
    front.setAttribute('aria-hidden', String(to));
    scrambleTo(label, to ? 'What’s saved' : 'What you see');
    toggleBtn?.setAttribute('aria-pressed', String(to));
    gsap.to(card, { rotateY: to ? 180 : 0, duration: reduced ? 0 : 1.2, ease: 'power3.inOut' });
    gsap.fromTo(card, { scale: 1 }, { scale: 0.94, duration: 0.6, yoyo: true, repeat: 1, ease: 'power2.inOut' });
    play('key');
  };
  card.addEventListener('click', () => flip());
  toggleBtn?.addEventListener('click', () => flip());
  if (!reduced) {
    ScrollTrigger.create({ trigger: card, start: 'center 55%', once: true, onEnter: () => setTimeout(() => flip(true), 700) });
    card.addEventListener('pointermove', e => {
      const r = card.getBoundingClientRect();
      const x = (e.clientX - r.left) / r.width - 0.5, y = (e.clientY - r.top) / r.height - 0.5;
      gsap.to(card, { rotateX: -y * 10, rotateY: (flipped ? 180 : 0) + x * 14, duration: 0.6, ease: 'power3.out', overwrite: 'auto' });
    });
    card.addEventListener('pointerleave', () => gsap.to(card, { rotateX: 0, rotateY: flipped ? 180 : 0, duration: 0.8, ease: EASE }));
  }
};

/* ---------------- Film ---------------- */
export const initFilm = () => {
  const frame = $('[data-film]');
  const video = $<HTMLVideoElement>('[data-film-video]');
  const btn = $<HTMLButtonElement>('[data-film-play]');
  if (!frame || !video || !btn) return;
  const source = $<HTMLSourceElement>('source', video)!;
  let loaded = false;
  const reduced = document.documentElement.classList.contains('reduced');
  ScrollTrigger.create({
    trigger: frame, start: 'top 140%', end: 'bottom -40%',
    onToggle: st => {
      // The poster waits too: a poster attribute is fetched at once, and it would compete with the hero.
      if (st.isActive && !video.poster) video.poster = video.dataset.poster!;
      if (st.isActive && !loaded && !reduced) { loaded = true; source.src = source.dataset.src!; video.load(); }
      if (frame.classList.contains('is-playing')) { if (!st.isActive) video.pause(); return; }
      if (st.isActive && !reduced) void video.play().catch(() => {}); else video.pause();
    },
  });
  btn.addEventListener('click', () => {
    frame.classList.add('is-playing');
    video.pause();
    video.muted = false;
    video.loop = false;
    video.controls = true;
    video.preload = 'auto';
    const full = matchMedia('(max-width: 760px)').matches ? '/media/film/type-film-720.mp4' : '/media/film/type-film.mp4';
    video.innerHTML = matchMedia('(max-width: 760px)').matches ? `<source src="${full}" type="video/mp4" />`
      : `<source src="/media/film/type-film.webm" type="video/webm" /><source src="${full}" type="video/mp4" />`;
    video.load();
    void video.play().catch(() => {});
    video.focus();
  });
};

/* ---------------- Meet: callouts pop in around the window ---------------- */
export const initMeet = (reduced: boolean) => {
  const callouts = $$('[data-callout]');
  if (!callouts.length || reduced) return;
  gsap.set(callouts, { opacity: 0, scale: 0.8, y: 12 });
  ScrollTrigger.create({
    trigger: '[data-gl-window="meet"]', start: 'top 45%',
    onEnter: () => gsap.to(callouts, { opacity: 1, scale: 1, y: 0, duration: 0.8, stagger: 0.12, ease: 'back.out(1.8)' }),
    onLeaveBack: () => gsap.to(callouts, { opacity: 0, scale: 0.8, y: 12, duration: 0.4, stagger: 0.04, ease: EASE_UI }),
  });
  // The window glides on into the theme journey; the callouts stay behind, so they leave first.
  const list = callouts[0].parentElement!;
  ScrollTrigger.create({
    trigger: '[data-gl-window="meet"]', start: 'bottom 62%',
    onEnter: () => gsap.to(list, { opacity: 0, y: -16, duration: 0.45, ease: EASE_UI, overwrite: true }),
    onLeaveBack: () => gsap.to(list, { opacity: 1, y: 0, duration: 0.6, ease: EASE, overwrite: true }),
  });
};

/* ---------------- Nav, magnetic buttons, image tilt ---------------- */
export const initChrome = (reduced: boolean) => {
  const nav = $('[data-nav]');
  ScrollTrigger.create({ start: 80, end: 'max', onToggle: st => nav?.classList.toggle('is-scrolled', st.isActive) });
  $$<HTMLAnchorElement>('.nav-links a').forEach(a => {
    const target = $(a.getAttribute('href')!);
    if (target) ScrollTrigger.create({ trigger: target, start: 'top 50%', end: 'bottom 50%', onToggle: st => a.classList.toggle('is-active', st.isActive) });
  });
  if (reduced || matchMedia('(hover: none)').matches) return;
  $$('[data-magnetic]').forEach(el => {
    const xTo = gsap.quickTo(el, 'x', { duration: 0.6, ease: 'power3.out' });
    const yTo = gsap.quickTo(el, 'y', { duration: 0.6, ease: 'power3.out' });
    el.addEventListener('pointermove', e => {
      const r = el.getBoundingClientRect();
      xTo((e.clientX - (r.left + r.width / 2)) * 0.32);
      yTo((e.clientY - (r.top + r.height / 2)) * 0.4);
    });
    el.addEventListener('pointerleave', () => { gsap.to(el, { x: 0, y: 0, duration: 1, ease: 'elastic.out(1, 0.35)', overwrite: true }); });
  });
  $$('.shot img').forEach(img => {
    const fig = img.parentElement!;
    fig.addEventListener('pointermove', e => {
      const r = img.getBoundingClientRect();
      const x = (e.clientX - r.left) / r.width - 0.5, y = (e.clientY - r.top) / r.height - 0.5;
      gsap.to(img, { rotateY: x * 8, rotateX: -y * 8, transformPerspective: 1200, duration: 0.6, ease: 'power3.out', overwrite: 'auto' });
    });
    fig.addEventListener('pointerleave', () => gsap.to(img, { rotateY: 0, rotateX: 0, duration: 0.9, ease: EASE }));
  });
  // Screenshots rise and straighten as they scroll in.
  $$('.shot').forEach(fig => {
    if (fig.closest('[data-deck]')) return;
    gsap.fromTo(fig, { rotateX: 14, transformPerspective: 1400, transformOrigin: '50% 100%' }, { rotateX: 0, ease: 'none', scrollTrigger: { trigger: fig, start: 'top 100%', end: 'top 55%', scrub: true } });
  });
};
