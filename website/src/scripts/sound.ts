// Type's typing sounds, ported from Type/Editor/TypingSounds.swift: the same voices, synthesized in the browser.
export type Profile = 'mechanical' | 'typewriter' | 'soft' | 'thock' | 'clicky' | 'bubble';
export type Kind = 'key' | 'space' | 'returnKey' | 'delete';
const PROFILES: Profile[] = ['mechanical', 'typewriter', 'soft', 'thock', 'clicky', 'bubble'];
const KINDS: Kind[] = ['key', 'space', 'returnKey', 'delete'];

interface Voice {
  duration: number; bodyHz: number; bodyDecay: number; bodyGain: number; clickDecay: number; clickGain: number; brightness: number;
  secondClickAt?: number; partials?: [number, number, number][]; sweep?: [number, number, number]; tailAt?: number; tailGain?: number;
}
const V = (duration: number, bodyHz: number, bodyDecay: number, bodyGain: number, clickDecay: number, clickGain: number, brightness: number, extra: Partial<Voice> = {}): Voice =>
  ({ duration, bodyHz, bodyDecay, bodyGain, clickDecay, clickGain, brightness, ...extra });

const voice = (p: Profile, k: Kind, s: number): Voice => {
  switch (p) {
    case 'mechanical': return {
      key: V(0.045, 210 + s * 22, 90, 0.45, 260, 0.55, 0.45),
      space: V(0.075, 130 + s * 12, 55, 0.6, 180, 0.45, 0.45),
      returnKey: V(0.11, 105 + s * 10, 38, 0.7, 140, 0.5, 0.45, { tailAt: 0.05, tailGain: 0.35 }),
      delete: V(0.04, 260 + s * 25, 110, 0.35, 320, 0.4, 0.45),
    }[k];
    case 'typewriter': {
      const metal: [number, number, number][] = [[1850 + s * 90, 70, 0.12], [2950 + s * 120, 90, 0.07]];
      return {
        key: V(0.09, 150 + s * 15, 70, 0.55, 160, 0.85, 0.75, { partials: metal }),
        space: V(0.12, 95 + s * 8, 40, 0.65, 120, 0.6, 0.55, { partials: [[1300, 60, 0.06]] }),
        returnKey: V(0.75, 80, 18, 0.45, 14, 0.22, 0.3, { partials: [[2093 + s * 8, 4.5, 0.22], [4186, 7, 0.06]], tailAt: 0.28, tailGain: 0.6 }),
        delete: V(0.07, 190 + s * 15, 90, 0.4, 220, 0.6, 0.7, { partials: [[2400, 110, 0.05]] }),
      }[k];
    }
    case 'soft': return {
      key: V(0.04, 240 + s * 18, 140, 0.25, 300, 0.32, 0.12),
      space: V(0.06, 170 + s * 10, 90, 0.32, 220, 0.3, 0.1),
      returnKey: V(0.07, 150 + s * 8, 75, 0.35, 200, 0.32, 0.1),
      delete: V(0.035, 280 + s * 20, 160, 0.22, 340, 0.28, 0.12),
    }[k];
    case 'thock': return {
      key: V(0.08, 105 + s * 9, 34, 0.9, 240, 0.25, 0.22),
      space: V(0.12, 72 + s * 5, 24, 1.0, 160, 0.22, 0.18),
      returnKey: V(0.13, 66 + s * 5, 22, 1.0, 150, 0.25, 0.18, { tailAt: 0.045, tailGain: 0.4 }),
      delete: V(0.07, 125 + s * 9, 40, 0.8, 260, 0.22, 0.22),
    }[k];
    case 'clicky': return {
      key: V(0.05, 320 + s * 30, 140, 0.25, 520, 0.75, 0.85, { secondClickAt: 0.011 + s * 0.001 }),
      space: V(0.07, 190 + s * 15, 80, 0.4, 420, 0.6, 0.8, { secondClickAt: 0.014 }),
      returnKey: V(0.09, 170 + s * 12, 65, 0.45, 380, 0.65, 0.8, { secondClickAt: 0.016, tailAt: 0.05, tailGain: 0.3 }),
      delete: V(0.045, 360 + s * 30, 160, 0.2, 560, 0.65, 0.85, { secondClickAt: 0.01 }),
    }[k];
    case 'bubble': return {
      key: V(0.06, 0, 60, 0.5, 900, 0.05, 0.3, { sweep: [380 + s * 40, 900 + s * 70, 0.035] }),
      space: V(0.08, 0, 45, 0.55, 900, 0.05, 0.3, { sweep: [260 + s * 20, 600 + s * 40, 0.05] }),
      returnKey: V(0.12, 0, 30, 0.55, 900, 0.05, 0.3, { sweep: [220, 760, 0.07] }),
      delete: V(0.05, 0, 70, 0.45, 900, 0.05, 0.3, { sweep: [900 + s * 50, 420, 0.03] }),
    }[k];
  }
};

// The app's xorshift64 generator, so the browser makes the same noise.
const M64 = (1n << 64n) - 1n;
const rng = (seed: bigint) => {
  let state = seed === 0n ? 0x9E3779B97F4A7C15n : seed & M64;
  return () => {
    state ^= (state << 13n) & M64;
    state ^= state >> 7n;
    state ^= (state << 17n) & M64;
    return Number(state % 2000001n) / 1000000 - 1;
  };
};

const SR = 44100;
const render = (p: Profile, k: Kind, seed: number): Float32Array => {
  const v = voice(p, k, seed);
  const next = rng(BigInt(seed + 1) * 2654435761n + BigInt(KINDS.indexOf(k) * 7919) + BigInt(PROFILES.indexOf(p) * 104729));
  const frames = Math.floor(v.duration * SR);
  const out = new Float32Array(frames);
  let lastNoise = 0, lowpass = 0, tailLow = 0, phase = 0;
  for (let i = 0; i < frames; i++) {
    const t = i / SR;
    const noise = next();
    const hp = noise - lastNoise; lastNoise = noise;
    lowpass += (hp - lowpass) * v.brightness;
    let x = lowpass * Math.exp(-t * v.clickDecay) * v.clickGain;
    if (v.secondClickAt !== undefined && t >= v.secondClickAt) x += lowpass * Math.exp(-(t - v.secondClickAt) * v.clickDecay) * v.clickGain * 0.8;
    if (v.sweep) {
      const pr = Math.min(1, t / v.sweep[2]);
      phase += 2 * Math.PI * (v.sweep[0] + (v.sweep[1] - v.sweep[0]) * pr) / SR;
      x += Math.sin(phase) * Math.exp(-t * v.bodyDecay) * v.bodyGain;
    } else if (v.bodyHz > 0) x += Math.sin(2 * Math.PI * v.bodyHz * t) * Math.exp(-t * v.bodyDecay) * v.bodyGain;
    for (const [hz, decay, gain] of v.partials ?? []) x += Math.sin(2 * Math.PI * hz * t) * Math.exp(-t * decay) * gain;
    if (v.tailAt !== undefined && t > v.tailAt) {
      const t2 = t - v.tailAt;
      tailLow += (next() - tailLow) * 0.3;
      x += (tailLow * Math.exp(-t2 * 160) + Math.sin(2 * Math.PI * 90 * t2) * Math.exp(-t2 * 40)) * (v.tailGain ?? 0);
    }
    out[i] = x * Math.min(1, t * 4000) * Math.min(1, (v.duration - t) * 400) * 0.5;
  }
  return out;
};

let ctx: AudioContext | null = null;
let master: GainNode | null = null;
const cache = new Map<Profile, Map<Kind, AudioBuffer[]>>();
let enabled = false;
let profile: Profile = 'mechanical';
const listeners = new Set<(on: boolean) => void>();

const ensure = () => {
  if (!ctx) {
    const AC = window.AudioContext || (window as unknown as { webkitAudioContext: typeof AudioContext }).webkitAudioContext;
    ctx = new AC();
    master = ctx.createGain();
    master.gain.value = 0.6;
    master.connect(ctx.destination);
  }
  if (ctx.state === 'suspended') void ctx.resume();
  return ctx;
};

const buffers = (p: Profile) => {
  let set = cache.get(p);
  if (set) return set;
  const c = ensure();
  set = new Map();
  for (const k of KINDS) set.set(k, [0, 1, 2, 3].map(s => {
    const data = render(p, k, s);
    const b = c.createBuffer(1, data.length, SR);
    b.copyToChannel(data as Float32Array<ArrayBuffer>, 0);
    return b;
  }));
  cache.set(p, set);
  return set;
};

export const play = (kind: Kind, opts: { profile?: Profile; gain?: number; force?: boolean } = {}) => {
  if (!enabled && !opts.force) return;
  const c = ensure();
  const list = buffers(opts.profile ?? profile).get(kind)!;
  const src = c.createBufferSource();
  src.buffer = list[Math.floor(Math.random() * list.length)];
  src.playbackRate.value = 0.97 + Math.random() * 0.06;
  let node: AudioNode = src;
  if (opts.gain !== undefined) { const g = c.createGain(); g.gain.value = opts.gain; src.connect(g); node = g; }
  node.connect(master!);
  src.start();
};

export const kindFor = (key: string): Kind => key === ' ' ? 'space' : key === 'Enter' ? 'returnKey' : key === 'Backspace' || key === 'Delete' ? 'delete' : 'key';

export const preview = (p: Profile) => {
  const kinds: Kind[] = ['key', 'key', 'key', 'space', 'key', 'key', 'delete', 'key', 'returnKey'];
  kinds.forEach((k, i) => setTimeout(() => play(k, { profile: p, force: true }), i * 110));
};

export const soundOn = () => enabled;
export const onSound = (fn: (on: boolean) => void) => { listeners.add(fn); };
export const setProfile = (p: Profile) => { profile = p; if (enabled) buffers(p); };

export const setSound = (on: boolean) => {
  enabled = on;
  if (on) { ensure(); buffers(profile); }
  document.querySelectorAll<HTMLButtonElement>('[data-sound-toggle]').forEach(b => {
    b.setAttribute('aria-pressed', String(on));
    const label = b.querySelector('.sound-label');
    if (label) label.textContent = on ? 'Sound on' : 'Sound off';
  });
  listeners.forEach(fn => fn(on));
};

export const initSound = () => {
  document.querySelectorAll<HTMLButtonElement>('[data-sound-toggle]').forEach(b => b.addEventListener('click', () => {
    setSound(!enabled);
    if (enabled) play('key');
  }));
  document.querySelectorAll<HTMLButtonElement>('[data-profile]').forEach(b => b.addEventListener('click', () => {
    const p = b.dataset.profile as Profile;
    document.querySelectorAll('[data-profile]').forEach(x => x.setAttribute('aria-checked', String(x === b)));
    setProfile(p);
    if (!enabled) setSound(true);
    preview(p);
  }));
};
