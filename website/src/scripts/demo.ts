// A live slice of Type's editor: Markdown without the symbols, letters that fade in, a gliding caret, focus and typewriter modes.
import { ScrollTrigger } from 'gsap/ScrollTrigger';
import { play, kindFor } from './sound';

const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');

const SCRIPT = [
  '# Tuesday, first light\n',
  'The kettle is on and the street is still blue. ',
  'This is the hour I like best: **nothing asked of me** but a page.\n',
  'Write the thing only *you* can write. ==Then read it aloud.==',
];

export const initDemo = (reduced: boolean) => {
  const demo = document.querySelector<HTMLElement>('[data-demo]');
  if (!demo) return;
  const page = demo.querySelector<HTMLElement>('[data-demo-page]')!;
  const mirror = demo.querySelector<HTMLElement>('[data-demo-mirror]')!;
  const caret = demo.querySelector<HTMLElement>('[data-demo-caret]')!;
  const input = demo.querySelector<HTMLTextAreaElement>('[data-demo-input]')!;
  const stats = demo.querySelector<HTMLElement>('[data-demo-stats]')!;
  const focusBtn = demo.querySelector<HTMLButtonElement>('[data-demo-focus]')!;
  const twBtn = demo.querySelector<HTMLButtonElement>('[data-demo-typewriter]')!;

  let prev = '';
  let typewriter = false;
  let shift = 0;
  let typingTimer = 0;

  // Inline Markdown: markers stay visible only on the paragraph with the caret, like the app.
  const inline = (s: string) => esc(s)
    .replace(/\*\*([^*\n]+)\*\*/g, '<span class="mk">**</span><b>$1</b><span class="mk">**</span>')
    .replace(/(^|[^*])\*([^*\n]+)\*(?!\*)/g, '$1<span class="mk">*</span><i>$2</i><span class="mk">*</span>')
    .replace(/==([^=\n]+)==/g, '<span class="mk">==</span><mark>$1</mark><span class="mk">==</span>');

  const render = () => {
    const v = input.value;
    const pos = input.selectionStart ?? v.length;
    // Characters added since the last render fade in.
    let start = 0;
    while (start < v.length && start < prev.length && v[start] === prev[start]) start++;
    const added = v.length - prev.length > 0 && v.length - prev.length < 40 ? v.length - prev.length : 0;
    prev = v;
    const marker = '⁣';
    const fresh = '⁤';
    const endFresh = '⁢';
    let withMarks = v.slice(0, pos) + marker + v.slice(pos);
    if (added) {
      const a = start + (start >= pos ? 1 : 0);
      const b = start + added + (start + added > pos ? 1 : 0);
      withMarks = withMarks.slice(0, a) + fresh + withMarks.slice(a, b) + endFresh + withMarks.slice(b);
    }
    const paras = withMarks.split('\n');
    mirror.innerHTML = paras.map(p => {
      const current = p.includes(marker);
      const heading = /^[⁣⁤⁢]*#{1,3} /.test(p);
      let body = inline(p);
      if (heading) body = body.replace(/^([⁣⁤⁢]*)(#{1,3} )/, '$1<span class="mk">$2</span>');
      body = body.replace(/⁤/g, '<span class="fresh">').replace(/⁢/g, '</span>').replace(/⁣/g, '<span class="cm"></span>');
      return `<span class="para${heading ? ' h' : ''}${current ? ' is-current' : ''}">${body || '<span class="cm-empty"></span>'}</span>`;
    }).join('');
    placeCaret();
    const words = (v.replace(/[#*=]/g, ' ').match(/[\p{L}\p{N}’'-]+/gu) ?? []).length;
    const minutes = Math.max(1, Math.round(words / 230));
    stats.textContent = `${words} ${words === 1 ? 'word' : 'words'} · ${v.length} characters · ${minutes} min read`;
  };

  const placeCaret = () => {
    const cm = mirror.querySelector<HTMLElement>('.cm');
    if (!cm) return;
    const pr = page.getBoundingClientRect();
    const r = cm.getBoundingClientRect();
    const lh = parseFloat(getComputedStyle(cm.parentElement!).fontSize) * 1.25;
    const x = r.left - pr.left;
    const yRaw = r.top - pr.top - shift;
    const h = page.clientHeight;
    // Keep the caret in view; in typewriter mode keep its line in the middle.
    let target = shift;
    if (typewriter) target = Math.max(0, yRaw - h * 0.42);
    else if (yRaw - shift > h - 96) target = yRaw - (h - 96);
    else if (yRaw - shift < 40) target = Math.max(0, yRaw - 40);
    shift = target;
    mirror.style.transform = `translateY(${-shift}px)`;
    caret.style.height = `${lh}px`;
    caret.style.transform = `translate(${x}px, ${yRaw - shift - (lh - r.height) / 2}px)`;
  };

  const markTyping = () => {
    demo.classList.add('is-typing');
    clearTimeout(typingTimer);
    typingTimer = window.setTimeout(() => demo.classList.remove('is-typing'), 500);
  };

  input.addEventListener('input', () => { render(); markTyping(); });
  input.addEventListener('keydown', e => {
    stopAuto();
    if (e.metaKey || e.ctrlKey || e.altKey) return;
    if (e.key.length === 1 || ['Enter', 'Backspace', 'Delete'].includes(e.key)) play(kindFor(e.key));
  });
  ['click', 'keyup', 'select'].forEach(ev => input.addEventListener(ev, () => { render(); }));
  input.addEventListener('focus', () => { demo.classList.add('has-focus'); stopAuto(); });
  input.addEventListener('blur', () => demo.classList.remove('has-focus'));
  input.addEventListener('pointerdown', stopAuto);

  const toggle = (btn: HTMLButtonElement, fn: (on: boolean) => void) => btn.addEventListener('click', () => {
    const on = btn.getAttribute('aria-pressed') !== 'true';
    btn.setAttribute('aria-pressed', String(on));
    fn(on);
    render();
  });
  toggle(focusBtn, on => demo.classList.toggle('is-focus', on));
  toggle(twBtn, on => { typewriter = on; });

  // Autotype the opening lines once the demo comes into view, until the visitor takes over.
  let auto = 0;
  let autoStopped = false;
  function stopAuto() { autoStopped = true; clearTimeout(auto); }
  const typeOut = () => {
    const full = SCRIPT.join('');
    let i = 0;
    demo.classList.add('has-focus');
    const step = () => {
      if (autoStopped) return;
      if (i >= full.length) { demo.classList.remove('has-focus'); return; }
      const ch = full[i++];
      input.value += ch;
      input.setSelectionRange(input.value.length, input.value.length);
      render(); markTyping();
      play(kindFor(ch === '\n' ? 'Enter' : ch), { gain: 0.7 });
      const pause = ch === '\n' ? 420 : /[.,:]/.test(ch) ? 220 : ch === ' ' ? 70 : 32 + Math.random() * 46;
      auto = window.setTimeout(step, pause);
    };
    step();
  };

  if (reduced) {
    input.value = SCRIPT.join('');
    render();
  } else {
    render();
    ScrollTrigger.create({ trigger: demo, start: 'top 70%', once: true, onEnter: () => { if (!autoStopped) typeOut(); } });
  }
  new ResizeObserver(() => placeCaret()).observe(page);
};
