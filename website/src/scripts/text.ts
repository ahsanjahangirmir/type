// Text motion: masked rotate-rise reveals (Lusion's recipe), fade-up reveals, and scrambled labels.
import { gsap } from 'gsap';
import { ScrollTrigger } from 'gsap/ScrollTrigger';
import { SplitText } from 'gsap/SplitText';
import { ScrambleTextPlugin } from 'gsap/ScrambleTextPlugin';

gsap.registerPlugin(ScrollTrigger, SplitText, ScrambleTextPlugin);

export const EASE = 'house';
export const EASE_UI = 'ui';

const splits = new Map<HTMLElement, SplitText>();

/** Splits every [data-split] heading once and hides its pieces under their masks. */
export const prepareSplits = async (reduced: boolean) => {
  for (const el of document.querySelectorAll<HTMLElement>('[data-split]')) {
    const chars = el.dataset.split === 'chars';
    // A split span inside a heading hides its pieces; the heading itself carries the full text.
    const heading = el.closest<HTMLElement>('h1, h2, h3');
    const inner = heading && heading !== el;
    if (inner && !heading.hasAttribute('aria-label')) {
      const lines = Array.from(heading.querySelectorAll('.line'), l => (l.textContent ?? '').trim()).filter(Boolean);
      heading.setAttribute('aria-label', lines.length ? lines.join(' ') : (heading.textContent ?? '').trim());
    }
    const split = SplitText.create(el, {
      type: chars ? 'words,chars' : 'lines,words',
      mask: chars ? 'words' : 'lines',
      wordsClass: 'split-word',
      charsClass: 'split-char',
      linesClass: 'split-line',
      aria: inner ? 'hidden' : 'auto',
    });
    splits.set(el, split);
    if (!reduced) gsap.set(chars ? split.chars : split.words, chars ? { yPercent: 110, rotate: 10, transformOrigin: '0% 100%' } : { yPercent: 170, rotate: 15, transformOrigin: '0% 100%' });
    await new Promise(r => setTimeout(r, 0));
  }
};

/** The rise for one split heading. */
export const riseIn = (el: HTMLElement, delay = 0) => {
  const split = splits.get(el);
  if (!split) return gsap.timeline();
  const chars = el.dataset.split === 'chars';
  return gsap.timeline({ delay }).to(chars ? split.chars : split.words, chars
    ? { yPercent: 0, rotate: 0, duration: 0.9, stagger: 0.033, ease: EASE }
    : { yPercent: 0, rotate: 0, duration: 1.0, stagger: 0.05, ease: EASE });
};

/** Scroll-driven, reversible reveals for headings and [data-reveal] blocks outside the hero. */
export const bindReveals = (reduced: boolean) => {
  if (reduced) {
    document.querySelectorAll<HTMLElement>('[data-reveal]').forEach(el => { el.style.opacity = '1'; el.style.transform = 'none'; });
    return;
  }
  splits.forEach((_, el) => {
    if (el.closest('.hero')) return;
    const tl = riseIn(el).pause();
    ScrollTrigger.create({ trigger: el, start: 'top 88%', onEnter: () => tl.play(), onLeaveBack: () => tl.reverse() });
  });
  ScrollTrigger.batch(document.querySelectorAll<HTMLElement>('[data-reveal]:not(.hero [data-reveal])'), {
    start: 'top 92%',
    onEnter: batch => gsap.to(batch, { opacity: 1, y: 0, duration: 1.1, stagger: 0.08, ease: EASE, overwrite: true }),
    onLeaveBack: batch => gsap.to(batch, { opacity: 0, y: 28, duration: 0.5, stagger: 0.03, ease: EASE_UI, overwrite: true }),
  });
};

/** Nav labels scramble on hover at about forty characters a second. */
export const bindScramble = () => {
  document.querySelectorAll<HTMLElement>('[data-scramble]').forEach(el => {
    const text = el.textContent ?? '';
    el.setAttribute('aria-label', text);
    el.addEventListener('pointerenter', () => gsap.to(el, { duration: Math.max(0.3, text.length / 40), scrambleText: { text, chars: 'lowerCase', speed: 1, revealDelay: 0.05 }, ease: 'none', overwrite: true }));
  });
};

export const scrambleTo = (el: HTMLElement, text: string, duration = Math.max(0.35, text.length / 40)) =>
  gsap.to(el, { duration, scrambleText: { text, chars: 'abcdefghijklmnopqrstuvwxyz#*-[]', speed: 1 }, ease: 'none', overwrite: true });
