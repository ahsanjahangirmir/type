// Boots the page: smooth scroll, an honest preloader, the 3D stage, and every section's motion.
import { gsap } from 'gsap';
import { ScrollTrigger } from 'gsap/ScrollTrigger';
import { CustomEase } from 'gsap/CustomEase';
import Lenis from 'lenis';
import { initThemeControls, onTheme, current } from './theme';
import { initSound } from './sound';
import { prepareSplits, bindReveals, bindScramble, riseIn, EASE } from './text';
import { initDemo } from './demo';
import { journey, journeyStates, initThemes, initOutline, initBoard, initDiagrams, initQuickly, initFonts, initFlip, initFilm, initMeet, initChrome } from './sections';
import type { Stage } from './gl';

gsap.registerPlugin(ScrollTrigger, CustomEase);
CustomEase.create('house', '0.35,0,0,1');
CustomEase.create('ui', '0.4,0,0.1,1');

const root = document.documentElement;

const webglOK = () => {
  try {
    const c = document.createElement('canvas');
    return !!c.getContext('webgl2');
  } catch { return false; }
};

/* ---------- Preloader: counts honestly, never faster than 100% a second, then a caret opens the page ---------- */
const preloader = () => {
  const el = document.querySelector<HTMLElement>('[data-preloader]');
  const digitsEl = document.querySelector<HTMLElement>('[data-pl-digits]');
  const fill = document.querySelector<HTMLElement>('[data-pl-fill]');
  const bar = document.querySelector<HTMLElement>('[data-pl-bar]');
  const caption = document.querySelector<HTMLElement>('[data-pl-caption]');
  if (el) el.style.animation = 'none';
  // Rolling odometer columns for the digits.
  const cols: HTMLElement[] = [];
  if (digitsEl) {
    digitsEl.textContent = '';
    for (let i = 0; i < 3; i++) {
      const col = document.createElement('span');
      col.className = 'pl-col';
      col.innerHTML = Array.from({ length: 10 }, (_, d) => `<span>${d}</span>`).join('');
      digitsEl.appendChild(col);
      cols.push(col);
    }
  }
  let target = 0, shown = 0, done = false;
  const start = performance.now();
  let last = start;
  let resolveDone: () => void;
  const finished = new Promise<void>(r => { resolveDone = r; });
  const frame = (t: number) => {
    const dt = Math.min(0.1, (t - last) / 1000);
    last = t;
    const eased = shown + (target - shown) * (1 - Math.exp(-7 * dt));
    shown = Math.min(eased, shown + dt / 1.0, target);
    if (target >= 1 && 1 - shown < 0.004) shown = 1;
    const pct = Math.round(shown * 100);
    const digits = String(pct).padStart(3, ' ').split('');
    cols.forEach((c, i) => {
      const d = digits[i];
      c.style.opacity = d === ' ' ? '0' : '1';
      c.style.width = d === ' ' ? '0' : '';
      c.style.transform = `translateY(${-(d === ' ' ? 0 : Number(d)) * 10}%)`;
    });
    if (fill) fill.style.transform = `scaleX(${shown})`;
    if (shown >= 1 && !done) { done = true; resolveDone(); return; }
    requestAnimationFrame(frame);
  };
  requestAnimationFrame(frame);

  const reveal = (onOpen: () => void) => {
    const tl = gsap.timeline();
    if (!el || !bar) { root.classList.add('loaded'); onOpen(); return tl; }
    const r = bar.getBoundingClientRect();
    const cx = r.left + r.width / 2, cy = r.top + r.height / 2;
    const diag = Math.hypot(innerWidth, innerHeight) * 1.25;
    // The cover is cut by a caret-shaped hole that grows and turns until the page shows through. It is a clip
    // path, not a growing element, so it moves no layout (and counts no layout shift).
    const hole = { w: 0, h: 0, rot: 0, r: 2 };
    const cut = () => {
      const W = innerWidth, H = innerHeight, hw = hole.w / 2, hh = hole.h / 2;
      const k = Math.min(hole.r, hw, hh), a = hole.rot * Math.PI / 180, c = Math.cos(a), s = Math.sin(a);
      const P = (x: number, y: number) => `${(cx + x * c - y * s).toFixed(1)} ${(cy + x * s + y * c).toFixed(1)}`;
      const arc = (x: number, y: number) => `A${k.toFixed(1)} ${k.toFixed(1)} 0 0 0 ${P(x, y)}`;
      // The outer edge runs clockwise and the hole counter-clockwise, so the hole is cut out under either fill rule.
      el.style.clipPath = hole.w <= 0 ? '' : `path('M0 0H${W}V${H}H0Z M${P(-hw + k, -hh)} ${arc(-hw, -hh + k)} L${P(-hw, hh - k)} ${arc(-hw + k, hh)} L${P(hw - k, hh)} ${arc(hw, hh - k)} L${P(hw, -hh + k)} ${arc(hw - k, -hh)} Z')`;
    };
    tl.to(cols, { yPercent: '-=100', opacity: 0, duration: 0.6, stagger: 0.07, ease: 'expo.inOut' }, 0)
      .to('.pl-pct', { opacity: 0, duration: 0.3 }, 0)
      .to(caption, { opacity: 0, y: -8, duration: 0.4, ease: 'ui' }, 0)
      // The progress bar becomes a caret.
      .to(bar, { width: 3, height: 64, borderRadius: 2, duration: 0.75, ease: 'expo.inOut' }, 0.1)
      .to(fill, { backgroundColor: '#0A7AFF', duration: 0.4 }, 0.2)
      .to(bar, { opacity: 0, duration: 0.01, repeat: 3, yoyo: true, repeatDelay: 0.22 }, 0.95)
      // The caret opens into the page.
      .set(hole, { w: 3, h: 64, onComplete: cut }, 1.75)
      .set(bar, { opacity: 0 }, 1.75)
      .to(hole, { w: diag, h: diag, rot: 0.6 * 57.3, r: 24, duration: 1.15, ease: 'expo.inOut', onUpdate: cut }, 1.75)
      .add(onOpen, 2.05)
      .add(() => root.classList.add('loaded'), 2.95);
    return tl;
  };
  return { set: (p: number) => { target = Math.max(target, Math.min(1, p)); }, finished, reveal, elapsed: () => performance.now() - start };
};

/* ---------- Hero entrance ---------- */
const heroIn = (reduced: boolean) => {
  const hero = document.querySelector<HTMLElement>('.hero');
  if (!hero) return;
  const reveals = hero.querySelectorAll<HTMLElement>('[data-reveal]');
  if (reduced) { reveals.forEach(r => { r.style.opacity = '1'; r.style.transform = 'none'; }); return; }
  const titles = hero.querySelectorAll<HTMLElement>('[data-split]');
  titles.forEach((t, i) => riseIn(t, 0.1 + i * 0.18));
  gsap.to(reveals, { opacity: 1, y: 0, duration: 1.1, stagger: 0.09, ease: EASE, delay: 0.45 });
  const caret = hero.querySelector('.hero-caret');
  if (caret) gsap.from(caret, { scaleY: 0, duration: 0.6, ease: EASE, delay: 0.9 });
  if (!root.classList.contains('gl-on')) gsap.from('.hero-icon-anchor .gl-fallback', { scale: 0.6, rotate: -12, opacity: 0, duration: 1.4, ease: EASE });
};

const nextTask = () => new Promise<void>(r => {
  const sch = (globalThis as { scheduler?: { yield?: () => Promise<void> } }).scheduler;
  if (sch?.yield) void sch.yield().then(r); else setTimeout(r, 0);
});
const idle = (timeout: number) => new Promise<void>(r => {
  if ('requestIdleCallback' in window) (window as Window & { requestIdleCallback: (cb: () => void, o?: { timeout: number }) => void }).requestIdleCallback(() => r(), { timeout });
  else setTimeout(r, 300);
});

export const boot = async () => {
  const reduced = root.classList.contains('reduced');
  history.scrollRestoration = 'manual';
  scrollTo(0, 0);
  initThemeControls();
  initSound();

  const pl = preloader();
  // Phones and small screens show the page first and bring the 3D stage in right after.
  const lite = innerWidth < 761 || matchMedia('(pointer: coarse)').matches;
  let fontsDone = 0, chunkDone = 0, stageP = 0, compiled = 0;
  const update = () => pl.set(fontsDone * 0.12 + chunkDone * 0.13 + stageP * 0.45 + compiled * 0.3);
  const fonts = document.fonts.ready.then(() => { fontsDone = 1; update(); });

  // Smooth scroll ("heavy glass": lerp 0.2), off for reduced motion.
  const lenis = reduced ? null : new Lenis({ lerp: 0.2, wheelMultiplier: 1, smoothWheel: true, syncTouch: false, anchors: { duration: 1.6 } });
  lenis?.stop();
  lenis?.on('scroll', ScrollTrigger.update);
  gsap.ticker.lagSmoothing(0);

  // The 3D stage.
  let stage: Stage | null = null;
  let introNow = false;
  const canvas = document.querySelector<HTMLCanvasElement>('canvas.gl');
  const wantGL = !reduced && !!canvas && webglOK();
  const loadStage = async () => {
    try {
      const { createStage } = await import('./gl');
      chunkDone = 1; update();
      const st = await createStage({
        canvas: canvas!, theme: current(), journey, journeyKeys: journeyStates.map(s => s.key),
        onProgress: p => { stageP = Math.min(1, p / 0.7); update(); },
      });
      stage = st;
      onTheme(s => st.setTheme(s, journey.active));
    } catch (err) {
      console.warn('Type site: 3D stage unavailable', err);
    }
    chunkDone = 1; stageP = 1; compiled = 1; update();
  };
  const joinStage = () => {
    if (!stage || root.classList.contains('gl-on')) return;
    root.classList.add('gl-on', 'gl-ready');
    if (introNow) stage.startIntro();
  };
  const stageReady = wantGL && !lite ? fonts.then(loadStage) : Promise.resolve();

  gsap.ticker.add((time, delta) => {
    lenis?.raf(time * 1000);
    stage?.tick(time, delta);
  });

  // Wire the sections up in small pieces so the page never stalls.
  await fonts;
  await prepareSplits(reduced);
  const inits: (() => void)[] = [
    () => initThemes(() => !!stage), () => initDemo(reduced), () => initOutline(reduced), () => initBoard(reduced),
    () => initDiagrams(reduced), () => initQuickly(reduced), () => initFonts(reduced), () => initFlip(reduced),
    () => initFilm(), () => initMeet(reduced), () => initChrome(reduced), () => bindScramble(),
  ];
  for (const fn of inits) { fn(); await nextTask(); }

  // Never hold the page longer than a few seconds, whatever the network does.
  const cap = new Promise<void>(r => setTimeout(r, 6500));
  await Promise.race([stageReady, cap]);
  compiled = 1; chunkDone = 1; stageP = 1; fontsDone = 1; update();
  await pl.finished;

  if (reduced) {
    root.classList.add('loaded');
    heroIn(true);
    bindReveals(true);
    ScrollTrigger.refresh();
    return;
  }
  joinStage();
  pl.reveal(() => {
    introNow = true;
    heroIn(false);
    stage?.startIntro();
    lenis?.start();
    if (location.hash.length > 1) { const t = document.querySelector<HTMLElement>(location.hash); if (t) lenis?.scrollTo(t, { duration: 1.8 }); }
  });
  await nextTask();
  bindReveals(false);
  ScrollTrigger.refresh();
  // On phones, or when the cap won, the stage arrives after the page and fades in.
  if (wantGL && lite) {
    await new Promise<void>(r => setTimeout(r, 1800));
    await idle(2500);
    await loadStage();
  } else await stageReady;
  joinStage();
};
