// The 3D stage: one fixed canvas behind the page. Its pieces follow DOM anchors, so layout stays in CSS.
// The Type icon (modelled in Blender) floats in the hero and finale with a clump of keycaps around it.
// One window plane carries the app's screenshots and dissolves between themes.
// A field of keycaps drifts in the distance and flips into each new theme. The cursor leaves a liquid wake.
import {
  WebGLRenderer, Scene, PerspectiveCamera, OrthographicCamera, Group, Mesh, InstancedMesh, PlaneGeometry, ShaderMaterial,
  MeshStandardMaterial, Color, Vector2, Vector3, Quaternion, Object3D, DirectionalLight, PMREMGenerator, CanvasTexture,
  Texture, TextureLoader, SRGBColorSpace, WebGLRenderTarget, HalfFloatType, LinearFilter, InstancedBufferAttribute, Fog,
  NoToneMapping, DynamicDrawUsage, type Material, type BufferGeometry,
} from 'three';
import { GLTFLoader } from 'three/examples/jsm/loaders/GLTFLoader.js';
import { RoundedBoxGeometry } from 'three/examples/jsm/geometries/RoundedBoxGeometry.js';
import { RoomEnvironment } from 'three/examples/jsm/environments/RoomEnvironment.js';
import type { ThemeState } from './theme';
import type { JourneyState } from './sections';
import { keycaps } from '../data/site';
import { play } from './sound';

export interface StageOptions {
  canvas: HTMLCanvasElement;
  theme: ThemeState;
  journey: JourneyState;
  journeyKeys: string[];
  onProgress: (p: number) => void;
}

const clamp = (v: number, a = 0, b = 1) => Math.min(b, Math.max(a, v));
const lerp = (a: number, b: number, t: number) => a + (b - a) * t;
const smooth = (a: number, b: number, v: number) => { const t = clamp((v - a) / (b - a)); return t * t * (3 - 2 * t); };
const easeIO = (t: number) => t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2;
const damp = (a: number, b: number, lambda: number, dt: number) => lerp(a, b, 1 - Math.exp(-lambda * dt));

const FOV = 30;
const CAM_Z = 14;
const TAN = Math.tan((FOV / 2) * Math.PI / 180);

/* ---------- Shaders ---------- */
const WINDOW_VERT = /* glsl */`
varying vec2 vUv;
void main() { vUv = uv; gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0); }`;

const WINDOW_FRAG = /* glsl */`
uniform sampler2D uA; uniform sampler2D uB; uniform float uMix; uniform vec2 uSize; uniform float uRadius;
uniform float uTime; uniform vec3 uEdge; uniform float uPad; uniform float uShadow; uniform float uOpacity;
varying vec2 vUv;
float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float noise(vec2 p) { vec2 i = floor(p), f = fract(p); vec2 u = f * f * (3.0 - 2.0 * f);
  return mix(mix(hash(i), hash(i + vec2(1, 0)), u.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), u.x), u.y); }
float fbm(vec2 p) { float v = 0.0, a = 0.5; for (int i = 0; i < 4; i++) { v += a * noise(p); p *= 2.03; a *= 0.5; } return v; }
float sdRound(vec2 p, vec2 b, float r) { vec2 q = abs(p) - b + r; return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r; }
void main() {
  vec2 uv = (vUv - 0.5) * uPad + 0.5;
  vec2 p = (vUv - 0.5) * uSize * uPad;
  // Derivatives first, so sampling inside the branches below still picks the right mip level.
  vec2 gx = dFdx(uv), gy = dFdy(uv);
  float sd = sdRound(p + vec2(0.0, uSize.y * 0.035), uSize * 0.5, uRadius);
  float sa = (1.0 - smoothstep(-uSize.y * 0.02, uSize.y * 0.09, sd)) * uShadow;
  float d = sdRound(p, uSize * 0.5, uRadius);
  if (d > 1.0 && sa <= 0.0) discard;
  float inside = 1.0 - smoothstep(-1.0, 1.0, d);
  vec4 c = vec4(0.0);
  if (d <= 1.0) {
    // Between themes: a wipe from top-left to bottom-right, with a glowing seam in the theme's accent.
    if (uMix <= 0.001) c = textureGrad(uA, uv, gx, gy);
    else if (uMix >= 0.999) c = textureGrad(uB, uv, gx, gy);
    else {
      // Mostly a diagonal sweep; the noise only roughens the edge so the seam reads as a line, not patches.
      float n = (uv.x * 0.62 + (1.0 - uv.y) * 0.38) * 0.8 + fbm(uv * vec2(3.2, 2.0) + vec2(uTime * 0.03, 0.0)) * 0.2;
      float th = uMix * 1.16 - 0.06;
      float m = smoothstep(th - 0.012, th + 0.012, n);
      c = mix(textureGrad(uB, uv, gx, gy), textureGrad(uA, uv, gx, gy), m);
      float seam = 1.0 - smoothstep(0.0, 0.022, abs(n - th));
      c.rgb = mix(c.rgb, uEdge, seam * 0.9);
      c.a = max(c.a, seam);
    }
  }
  float ca = c.a * inside;
  float alpha = ca + sa * (1.0 - ca);
  vec3 rgb = alpha > 0.0 ? (c.rgb * ca) / alpha : vec3(0.0);
  gl_FragColor = vec4(rgb, alpha * uOpacity);
  #include <colorspace_fragment>
}`;

const QUAD_VERT = /* glsl */`varying vec2 vUv; void main() { vUv = uv; gl_Position = vec4(position.xy, 0.0, 1.0); }`;

const VEL_FRAG = /* glsl */`
uniform sampler2D uPrev; uniform vec2 uMouse; uniform vec2 uDelta; uniform float uAspect; uniform float uRadius; uniform vec2 uTexel; uniform float uTime;
varying vec2 vUv;
vec2 curl(vec2 p) { float e = 0.1;
  float n1 = sin(p.y + e) * cos(p.x) , n2 = sin(p.y - e) * cos(p.x), n3 = sin(p.y) * cos(p.x + e), n4 = sin(p.y) * cos(p.x - e);
  return vec2(n1 - n2, -(n3 - n4)) / (2.0 * e); }
void main() {
  vec2 v = texture2D(uPrev, vUv).xy;
  vec2 c = curl(vUv * 12.0 + uTime * 0.4) * 0.6;
  vec2 adv = texture2D(uPrev, vUv - (v + c * length(v) * 0.15) * uTexel * 0.9).xy * 0.975;
  vec2 d = (vUv - uMouse) * vec2(uAspect, 1.0);
  adv += uDelta * exp(-dot(d, d) / (uRadius * uRadius));
  float l = length(adv);
  if (l > 80.0) adv *= 80.0 / l;
  gl_FragColor = vec4(adv, 0.0, 1.0);
}`;

const POST_FRAG = /* glsl */`
uniform sampler2D uScene; uniform sampler2D uVel; uniform vec2 uPx;
varying vec2 vUv;
void main() {
  vec2 v = texture2D(uVel, vUv).xy;
  vec2 off = -v * uPx * 0.09;
  vec4 c = texture2D(uScene, vUv + off);
  float r = texture2D(uScene, vUv + off * 1.6).r;
  float b = texture2D(uScene, vUv + off * 0.4).b;
  c.r = r; c.b = b;
  // Un-premultiply, encode to sRGB, premultiply again.
  vec3 rgb = c.a > 0.0 ? c.rgb / c.a : vec3(0.0);
  gl_FragColor = vec4(rgb, 1.0);
  #include <colorspace_fragment>
  gl_FragColor = vec4(gl_FragColor.rgb * c.a, c.a);
}`;

/* ---------- Glyph atlas for the keycaps ---------- */
const makeAtlas = () => {
  const cols = 8, rows = 4, cell = 128;
  const cv = document.createElement('canvas');
  cv.width = cols * cell; cv.height = rows * cell;
  const g = cv.getContext('2d')!;
  g.fillStyle = '#000'; g.fillRect(0, 0, cv.width, cv.height);
  g.fillStyle = '#fff'; g.textAlign = 'center'; g.textBaseline = 'middle';
  keycaps.forEach((ch, i) => {
    const x = (i % cols) * cell + cell / 2, y = Math.floor(i / cols) * cell + cell / 2;
    const symbol = /[⌘⌥⇧↩⌫→¶]/.test(ch);
    g.font = symbol ? `500 ${cell * 0.52}px -apple-system, "SF Pro Text", "Apple Symbols", "Segoe UI Symbol", system-ui, sans-serif`
      : `500 ${cell * 0.62}px "Fraunces Variable", Georgia, serif`;
    g.fillText(ch, x, y + (symbol ? 2 : 4));
  });
  const tex = new CanvasTexture(cv);
  tex.anisotropy = 4;
  return tex;
};

/* ---------- Keycap material: instance color body, glyph on the top face ---------- */
const makeKeyMaterial = (atlas: Texture) => {
  const mat = new MeshStandardMaterial({ color: 0xffffff, roughness: 0.38, metalness: 0, envMapIntensity: 0.95 });
  mat.onBeforeCompile = shader => {
    shader.uniforms.uAtlas = { value: atlas };
    shader.vertexShader = shader.vertexShader
      .replace('#include <common>', `#include <common>
attribute float aGlyph; attribute vec3 aGlyphColor;
varying vec2 vGlyphUv; varying float vTop; varying vec3 vGlyphColor;`)
      .replace('#include <begin_vertex>', `#include <begin_vertex>
vTop = normal.y;
vec2 cell = vec2(mod(aGlyph, 8.0), floor(aGlyph / 8.0));
vec2 l = clamp(position.xz / 0.78 + 0.5, 0.0, 1.0);
vGlyphUv = vec2((cell.x + l.x) / 8.0, 1.0 - (cell.y + l.y) / 4.0);
vGlyphColor = aGlyphColor;`);
    shader.fragmentShader = shader.fragmentShader
      .replace('#include <common>', `#include <common>
uniform sampler2D uAtlas; varying vec2 vGlyphUv; varying float vTop; varying vec3 vGlyphColor;`)
      .replace('#include <color_fragment>', `#include <color_fragment>
float glyph = texture2D(uAtlas, vGlyphUv).r * step(0.985, vTop);
diffuseColor.rgb = mix(diffuseColor.rgb, vGlyphColor, glyph);`);
  };
  mat.customProgramCacheKey = () => 'type-keycap';
  return mat;
};

interface Body { p: Vector3; v: Vector3; q: Quaternion; w: Vector3; flipAt: number; flipped: boolean; accent: boolean }
interface Drift { x: number; y: number; z: number; par: number; axis: Vector3; speed: number; q: Quaternion; s: number; flipAt: number; flipped: boolean; accent: boolean }

const breathe = () => new Promise(r => setTimeout(r, 0));

export const createStage = async (o: StageOptions) => {
  const { canvas } = o;
  const coarse = matchMedia('(pointer: coarse)').matches;
  const small = innerWidth < 761;
  const lite = coarse || small;
  const renderer = new WebGLRenderer({ canvas, alpha: true, antialias: true, powerPreference: 'high-performance', premultipliedAlpha: true });
  if (!renderer.capabilities.isWebGL2) throw new Error('WebGL2 is required');
  renderer.setClearColor(0x000000, 0);
  renderer.outputColorSpace = SRGBColorSpace;
  renderer.toneMapping = NoToneMapping;
  const usePost = !lite;
  // Full device resolution, so the app's screenshots stay as sharp as the page around them.
  const maxDpr = Math.min(2, devicePixelRatio || 1);
  let dpr = maxDpr;
  let W = innerWidth, H = innerHeight;

  const scene = new Scene();
  const camera = new PerspectiveCamera(FOV, W / H, 0.1, 100);
  camera.position.set(0, 0, CAM_Z);
  const pmrem = new PMREMGenerator(renderer);
  scene.environment = pmrem.fromScene(new RoomEnvironment(), 0.04).texture;
  pmrem.dispose();
  await breathe();
  const keyLight = new DirectionalLight(0xffffff, 1.6);
  keyLight.position.set(5, 7, 9);
  scene.add(keyLight);
  const rim = new DirectionalLight(0xbfd4ff, 0.9);
  rim.position.set(-7, -2, -4);
  scene.add(rim);
  const fog = new Fog(0x000000, CAM_Z + 2, CAM_Z + 22);
  scene.fog = fog;

  /* ----- progress: model 45%, screenshots 25%, then compile ----- */
  let pModel = 0, pTex = 0;
  const report = () => o.onProgress(clamp(pModel * 0.45 + pTex * 0.25));

  /* ----- the icon ----- */
  const gltf = await new GLTFLoader().loadAsync('/models/type-icon.glb', e => { if (e.total) { pModel = e.loaded / e.total; report(); } });
  pModel = 1; report();
  const icon = new Group();
  const iconInner = new Group();
  icon.add(iconInner);
  iconInner.add(gltf.scene);
  scene.add(icon);
  let caretMesh: Mesh | null = null;
  gltf.scene.traverse(obj => {
    const m = obj as Mesh;
    if (!m.isMesh) return;
    (m.material as MeshStandardMaterial).envMapIntensity = 1.1;
    if (m.name === 'Caret') caretMesh = m;
  });

  /* ----- keycaps ----- */
  await breathe();
  const atlas = makeAtlas();
  const keyMat = makeKeyMaterial(atlas);
  const baseGeo = new RoundedBoxGeometry(1, 0.56, 1, 3, 0.17);
  const makeKeys = (count: number) => {
    const geo = baseGeo.clone() as BufferGeometry;
    const glyphs = new Float32Array(count), colors = new Float32Array(count * 3);
    for (let i = 0; i < count; i++) glyphs[i] = i % keycaps.length;
    geo.setAttribute('aGlyph', new InstancedBufferAttribute(glyphs, 1));
    const gc = new InstancedBufferAttribute(colors, 3);
    gc.setUsage(DynamicDrawUsage);
    geo.setAttribute('aGlyphColor', gc);
    const mesh = new InstancedMesh(geo, keyMat, count);
    mesh.instanceMatrix.setUsage(DynamicDrawUsage);
    mesh.frustumCulled = false;
    for (let i = 0; i < count; i++) mesh.setColorAt(i, new Color(1, 1, 1));
    mesh.instanceColor!.setUsage(DynamicDrawUsage);
    scene.add(mesh);
    return { mesh, gc };
  };
  const CLUMP = lite ? 16 : 28;
  const DRIFT = lite ? 12 : 24;
  const clump = makeKeys(CLUMP);
  const drift = makeKeys(DRIFT);
  const rand = (a: number, b: number) => a + Math.random() * (b - a);
  const randomQ = () => new Quaternion().setFromAxisAngle(new Vector3(rand(-1, 1), rand(-1, 1), rand(-1, 1)).normalize(), rand(0, Math.PI * 2));
  const bodies: Body[] = Array.from({ length: CLUMP }, (_, i) => ({
    p: new Vector3(rand(-1, 1), rand(-1, 1), rand(-1, 1)).normalize().multiplyScalar(rand(9, 14)),
    v: new Vector3(), q: randomQ(), w: new Vector3(rand(-2, 2), rand(-2, 2), rand(-2, 2)), flipAt: -1, flipped: true, accent: i % 6 === 2,
  }));
  const drifts: Drift[] = Array.from({ length: DRIFT }, (_, i) => ({
    x: rand(-1, 1), y: rand(0, 1), z: rand(-18, -6), par: 0, axis: new Vector3(rand(-1, 1), rand(-1, 1), rand(-1, 1)).normalize(),
    speed: rand(0.08, 0.3) * (Math.random() < 0.5 ? -1 : 1), q: randomQ(), s: rand(0.34, 0.62), flipAt: -1, flipped: true, accent: i % 7 === 3,
  }));
  drifts.forEach(d => { d.par = lerp(0.85, 0.35, (d.z + 18) / 12); });

  await breathe();
  /* ----- the window plane ----- */
  const loader = new TextureLoader();
  // Screenshots are big (2400 px wide), so only the few in use live on the GPU. Each is decoded off the main
  // thread before upload, and the least recently used are let go once more than a handful are resident.
  const textures = new Map<string, Promise<Texture>>();
  const ready = new Map<string, Texture>();
  const lastUsed = new Map<string, number>();
  const RESIDENT = 6;
  const maxAniso = Math.min(8, renderer.capabilities.getMaxAnisotropy());
  const urlOf = (key: string) => `/media/themes/${key}${lite ? '-1200' : ''}.webp`;
  const tex = (key: string) => {
    let p = textures.get(key);
    if (!p) {
      p = loader.loadAsync(urlOf(key)).then(async t => {
        await (t.image as HTMLImageElement).decode?.().catch(() => {});
        t.colorSpace = SRGBColorSpace; t.anisotropy = maxAniso;
        renderer.initTexture(t);
        ready.set(key, t);
        lastUsed.set(key, now);
        return t;
      });
      p.catch(() => textures.delete(key));
      textures.set(key, p);
    }
    return p;
  };
  const evict = (keep: Set<string>) => {
    if (ready.size <= RESIDENT) return;
    const old = [...ready.keys()].filter(k => !keep.has(k)).sort((a, b) => (lastUsed.get(a) ?? 0) - (lastUsed.get(b) ?? 0));
    for (const k of old.slice(0, ready.size - RESIDENT)) { ready.get(k)!.dispose(); ready.delete(k); textures.delete(k); }
  };
  const blank = new Texture();
  const winMat = new ShaderMaterial({
    vertexShader: WINDOW_VERT, fragmentShader: WINDOW_FRAG, transparent: true, depthWrite: false, toneMapped: false,
    uniforms: {
      uA: { value: blank }, uB: { value: blank }, uMix: { value: 0 }, uSize: { value: new Vector2(1600, 1000) }, uRadius: { value: 14 },
      uTime: { value: 0 }, uEdge: { value: new Color() }, uPad: { value: 1.25 }, uShadow: { value: 0.32 }, uOpacity: { value: 1 },
    },
  });
  const win = new Mesh(new PlaneGeometry(1, 1), winMat);
  win.renderOrder = 2;
  scene.add(win);
  const keyOf = (s: ThemeState) => `${s.id}-${s.mode}`;
  let meetFrom = keyOf(o.theme), meetTo = meetFrom, meetMix = 1;
  const first = [keyOf(o.theme), o.journeyKeys[0], o.journeyKeys[1]];
  let loadedFirst = 0;
  await Promise.all([...new Set(first)].map(k => tex(k).then(() => { loadedFirst++; pTex = loadedFirst / new Set(first).size; report(); }).catch(() => {})));

  /* ----- post: liquid cursor wake ----- */
  const quadGeo = new PlaneGeometry(2, 2);
  const postCam = new OrthographicCamera(-1, 1, 1, -1, 0, 1);
  const rtOpts = { type: HalfFloatType, minFilter: LinearFilter, magFilter: LinearFilter, depthBuffer: false };
  const rtScene = usePost ? new WebGLRenderTarget(1, 1, { type: HalfFloatType, samples: 4 }) : null;
  let velA = usePost ? new WebGLRenderTarget(1, 1, rtOpts) : null;
  let velB = usePost ? new WebGLRenderTarget(1, 1, rtOpts) : null;
  const velMat = new ShaderMaterial({ vertexShader: QUAD_VERT, fragmentShader: VEL_FRAG, depthTest: false, depthWrite: false,
    uniforms: { uPrev: { value: null }, uMouse: { value: new Vector2(-1, -1) }, uDelta: { value: new Vector2() }, uAspect: { value: 1 }, uRadius: { value: 0.06 }, uTexel: { value: new Vector2() }, uTime: { value: 0 } } });
  const postMat = new ShaderMaterial({ vertexShader: QUAD_VERT, fragmentShader: POST_FRAG, depthTest: false, depthWrite: false, toneMapped: false,
    uniforms: { uScene: { value: null }, uVel: { value: null }, uPx: { value: new Vector2() } } });
  const velScene = new Scene(); velScene.add(new Mesh(quadGeo, velMat));
  const postScene = new Scene(); postScene.add(new Mesh(quadGeo, postMat));

  /* ----- sizing ----- */
  const resize = () => {
    W = innerWidth; H = innerHeight;
    const cap = Math.sqrt((3072 * 2048) / (W * H));
    const r = Math.min(dpr, cap);
    renderer.setPixelRatio(r);
    renderer.setSize(W, H, true);
    camera.aspect = W / H;
    camera.updateProjectionMatrix();
    if (rtScene && velA && velB) {
      rtScene.setSize(Math.round(W * r), Math.round(H * r));
      const vw = Math.max(1, Math.round(W / 4)), vh = Math.max(1, Math.round(H / 4));
      velA.setSize(vw, vh); velB.setSize(vw, vh);
      velMat.uniforms.uTexel.value.set(1 / vw, 1 / vh);
      velMat.uniforms.uAspect.value = W / H;
      velMat.uniforms.uRadius.value = Math.max(40, W / 20) / H;
      postMat.uniforms.uPx.value.set(1 / W, 1 / H);
    }
  };
  resize();
  addEventListener('resize', resize);

  /* ----- theme colors ----- */
  const col = (hex: string) => new Color(hex);
  let keyBody = new Color(), keyGlyph = new Color(), keyAccent = new Color(), keyOnAccent = new Color();
  const fogTarget = new Color();
  const paletteFor = (s: ThemeState) => {
    const sw = s.swatch;
    const body = s.mode === 'light' ? col(sw.page).lerp(col(sw.sidebar), 0.4) : col(sw.page).lerp(col(sw.ink), 0.1);
    return { body, glyph: col(sw.ink), accent: col(sw.accent), onAccent: col(sw.page), page: col(sw.page) };
  };
  const applyPalette = (s: ThemeState) => {
    const p = paletteFor(s);
    keyBody = p.body; keyGlyph = p.glyph; keyAccent = p.accent; keyOnAccent = p.onAccent; fogTarget.copy(p.page);
    winMat.uniforms.uEdge.value.copy(p.accent);
  };
  applyPalette(o.theme);
  fog.color.copy(fogTarget);
  const paint = (mesh: InstancedMesh, gc: InstancedBufferAttribute, i: number, accent: boolean) => {
    mesh.setColorAt(i, accent ? keyAccent : keyBody);
    const g = accent ? keyOnAccent : keyGlyph;
    gc.setXYZ(i, g.r, g.g, g.b);
  };
  bodies.forEach((b, i) => paint(clump.mesh, clump.gc, i, b.accent));
  drifts.forEach((d, i) => paint(drift.mesh, drift.gc, i, d.accent));

  let now = 0;
  const FLIP = 0.85;
  const setTheme = (s: ThemeState, borrowed: boolean) => {
    applyPalette(s);
    // A wave runs down the screen and every keycap turns over into the new colors.
    bodies.forEach(b => { b.flipAt = now + 0.05 + clamp(0.5 - b.p.y / 8) * 0.3 + Math.random() * 0.08; b.flipped = false; });
    drifts.forEach(d => { d.flipAt = now + 0.05 + clamp(1 - d.y) * 0.4 + Math.random() * 0.12; d.flipped = false; });
    if (!borrowed) {
      const k = keyOf(s);
      if (k !== meetTo) {
        meetFrom = meetMix > 0.5 ? meetTo : meetFrom; meetTo = k; meetMix = 0;
        void tex(k);
      }
    }
  };

  /* ----- pointer ----- */
  const mouse = new Vector2(W / 2, H / 2);
  const mousePrev = new Vector2(W / 2, H / 2);
  const mouseVel = new Vector2();
  let mouseActive = false;
  let lastHitSound = 0;
  addEventListener('pointermove', e => { mouse.set(e.clientX, e.clientY); if (!mouseActive) { mousePrev.copy(mouse); mouseActive = true; } }, { passive: true });
  document.addEventListener('pointerleave', () => { mouseActive = false; });
  let burst = 0;
  const burstAt = new Vector2(W / 2, H / 2);
  addEventListener('pointerdown', e => {
    const t = e.target as HTMLElement;
    if (t.closest('a, button, input, textarea, label, [role="button"], .theme-panel, video')) return;
    burstAt.set(e.clientX, e.clientY);
    burst = 1;
    spinVel += (e.clientX < W / 2 ? -1 : 1) * 5;
    play('space', { gain: 0.7 });
  });

  /* ----- anchors ----- */
  const q = (s: string) => document.querySelector<HTMLElement>(s);
  const anchors = { hero: q('[data-gl-icon="hero"]'), finale: q('[data-gl-icon="finale"]'), meet: q('[data-gl-window="meet"]'), themes: q('[data-gl-window="themes"]'), themesSection: q('[data-stage="themes"]') };
  const world = (r: DOMRect) => {
    const k = (2 * CAM_Z * TAN) / H;
    return { x: (r.left + r.width / 2 - W / 2) * k, y: -(r.top + r.height / 2 - H / 2) * k, w: r.width * k, h: r.height * k, cy: (r.top + r.height / 2) / H, vis: r.bottom > -H * 0.3 && r.top < H * 1.3 };
  };
  const mouseWorld = (z = 0) => {
    const visH = 2 * (CAM_Z - z) * TAN;
    const k = visH / H;
    return new Vector3((mouse.x - W / 2) * k, -(mouse.y - H / 2) * k, z);
  };

  /* ----- intro ----- */
  let intro = 0; // 0 → 1 once revealed
  let introStart = -1;
  const startIntro = () => { introStart = now; };

  /* ----- per-frame ----- */
  const center = new Vector3();
  let activeIcon: 'hero' | 'finale' | null = 'hero';
  let iconScale = 1;
  const tmpQ = new Quaternion(), tmpQ2 = new Quaternion(), tmpV = new Vector3(), tmpV2 = new Vector3();
  const dummy = new Object3D();
  const X = new Vector3(1, 0, 0);
  const iconRot = new Vector2();
  let spin = 0, spinVel = 0;
  let frameAvg = 16, slowFor = 0, fastFor = 0;
  let wakeOn = false;

  const flipAngle = (flipAt: number) => { const t = (now - flipAt) / FLIP; return t <= 0 || t >= 1 ? 0 : easeIO(t) * Math.PI * 2; };

  const stepClump = (dt: number, out: number) => {
    const k = 40, R = iconScale * 1.18 * (1 + out * 1.6), r = iconScale * 0.36;
    const m = mouseWorld(0);
    const kpx = (2 * CAM_Z * TAN) / H;
    const bx = (burstAt.x - W / 2) * kpx, by = -(burstAt.y - H / 2) * kpx;
    // Cursor velocity in world units per second.
    const mv = tmpV2.set(mouseVel.x, -mouseVel.y, 0).multiplyScalar(kpx / Math.max(dt, 1 / 240));
    const damping = Math.pow(0.2, dt);
    for (const b of bodies) {
      tmpV.copy(b.p).sub(center);
      // Spring to the centre, a gentle swirl, and a little extra pull in depth to keep the ring flat.
      b.v.x += (-tmpV.x * k - tmpV.y * 1.2) * dt;
      b.v.y += (-tmpV.y * k + tmpV.x * 1.2) * dt;
      b.v.z += -tmpV.z * k * 1.6 * dt;
      // The cursor sweeps through them.
      if (mouseActive) {
        const dx = b.p.x - m.x, dy = b.p.y - m.y, dist = Math.hypot(dx, dy), Rc = iconScale * 0.95;
        if (dist < Rc && dist > 1e-4) {
          const f = 1 - dist / Rc;
          b.v.x += (dx / dist) * f * 70 * dt + mv.x * f * 0.35;
          b.v.y += (dy / dist) * f * 70 * dt + mv.y * f * 0.35;
          b.v.z += f * 10 * dt * (b.p.z > center.z ? 1 : -1);
          const hit = f * mv.length();
          if (hit > 6 && now - lastHitSound > 0.07) { lastHitSound = now; play('key', { gain: Math.min(0.8, hit / 30) }); }
        }
      }
      if (burst) {
        const dx = b.p.x - bx, dy = b.p.y - by, dz = b.p.z - center.z, dist = Math.max(0.3, Math.hypot(dx, dy, dz));
        const f = 26 / (0.6 + dist);
        b.v.x += (dx / dist) * f + rand(-4, 4); b.v.y += (dy / dist) * f + rand(-4, 4); b.v.z += rand(-6, 10);
        b.w.set(rand(-14, 14), rand(-14, 14), rand(-14, 14));
      }
      b.v.multiplyScalar(damping);
      b.p.addScaledVector(b.v, dt);
      // The icon is a solid cylinder along the view axis: keycaps can circle it but never cover its face.
      const ox = b.p.x - center.x, oy = b.p.y - center.y, od = Math.hypot(ox, oy);
      if (od < R + r) {
        const nx = od > 1e-4 ? ox / od : 1, ny = od > 1e-4 ? oy / od : 0;
        b.p.x = center.x + nx * (R + r); b.p.y = center.y + ny * (R + r);
        const vn = b.v.x * nx + b.v.y * ny;
        if (vn < 0) { b.v.x -= (1 + 0.8) * vn * nx; b.v.y -= (1 + 0.8) * vn * ny; }
      }
      if (b.p.z > center.z + 3.5) { b.p.z = center.z + 3.5; b.v.z = Math.min(0, b.v.z); }
    }
    // Sphere collisions between keycaps, restitution 0.8.
    for (let i = 0; i < bodies.length; i++) for (let j = i + 1; j < bodies.length; j++) {
      const a = bodies[i], b = bodies[j];
      const dx = b.p.x - a.p.x, dy = b.p.y - a.p.y, dz = b.p.z - a.p.z;
      const d2 = dx * dx + dy * dy + dz * dz, min = r * 2;
      if (d2 >= min * min || d2 < 1e-8) continue;
      const d = Math.sqrt(d2), nx = dx / d, ny = dy / d, nz = dz / d, push = (min - d) / 2;
      a.p.x -= nx * push; a.p.y -= ny * push; a.p.z -= nz * push;
      b.p.x += nx * push; b.p.y += ny * push; b.p.z += nz * push;
      const rv = (b.v.x - a.v.x) * nx + (b.v.y - a.v.y) * ny + (b.v.z - a.v.z) * nz;
      if (rv < 0) {
        const j2 = -(1 + 0.8) * rv / 2;
        a.v.x -= j2 * nx; a.v.y -= j2 * ny; a.v.z -= j2 * nz;
        b.v.x += j2 * nx; b.v.y += j2 * ny; b.v.z += j2 * nz;
        a.w.x += rv * 1.5 * ny; a.w.y -= rv * 1.5 * nx; b.w.x -= rv * 1.5 * ny; b.w.y += rv * 1.5 * nx;
      }
    }
    // Keycaps roll the way they move.
    for (const b of bodies) {
      b.w.x += b.v.y * 0.9 * dt * 4; b.w.y -= b.v.x * 0.9 * dt * 4;
      b.w.multiplyScalar(Math.pow(0.35, dt));
      const ang = b.w.length() * dt;
      if (ang > 1e-5) { tmpV.copy(b.w).normalize(); tmpQ.setFromAxisAngle(tmpV, ang); b.q.premultiply(tmpQ); }
    }
    burst = 0;
  };

  const tick = (time: number, dtMs: number) => {
    const dt = Math.min(dtMs / 1000, 1 / 30);
    now = time;
    if (introStart >= 0) intro = clamp((now - introStart) / 1.6);
    mouseVel.subVectors(mouse, mousePrev);
    mousePrev.copy(mouse);

    // Fog and window seam follow the theme.
    fog.color.lerp(fogTarget, 1 - Math.exp(-6 * dt));

    /* icon + clump */
    const hero = anchors.hero ? world(anchors.hero.getBoundingClientRect()) : null;
    const fin = anchors.finale ? world(anchors.finale.getBoundingClientRect()) : null;
    const heroRect = anchors.hero?.closest('section')?.getBoundingClientRect();
    const next: typeof activeIcon = hero?.vis ? 'hero' : fin?.vis ? 'finale' : null;
    const A = next === 'hero' ? hero : next === 'finale' ? fin : null;
    // Hero: the icon turns and recedes as you scroll away. Finale: it turns to face you as it arrives.
    const out = next === 'hero' && heroRect ? clamp(-heroRect.top / (heroRect.height * 0.8)) : 0;
    const arrive = next === 'finale' && fin ? clamp((1.25 - fin.cy) / 0.75) : 1;
    const away = out + (1 - arrive);
    if (A) {
      const prevCenter = center.clone();
      iconScale = (A.w * 0.81) / 2;
      center.set(A.x, A.y, next === 'hero' ? -out * 2.5 : 0);
      if (next !== activeIcon) {
        // Arriving at the other stage: bring the clump along, then burst it open for an entrance.
        tmpV.subVectors(center, prevCenter);
        bodies.forEach(b => b.p.add(tmpV));
        if (next === 'finale') { burstAt.set(W / 2, H * 0.4); burst = 1; }
      }
      activeIcon = next;
      icon.visible = true; clump.mesh.visible = true;
      const ie = easeIO(intro);
      // Idle float, a tilt toward the cursor, a turn as the hero scrolls away.
      const mx = mouseActive ? (mouse.x / W - 0.5) : 0, my = mouseActive ? (mouse.y / H - 0.5) : 0;
      iconRot.x = damp(iconRot.x, my * 0.5, 4, dt); iconRot.y = damp(iconRot.y, mx * 0.7, 4, dt);
      spinVel *= Math.pow(0.15, dt); spin += spinVel * dt;
      icon.position.copy(center);
      icon.position.y += Math.sin(now * 0.9) * iconScale * 0.04;
      icon.scale.setScalar(iconScale * (0.2 + 0.8 * ie) * (1 - away * 0.25));
      iconInner.rotation.set(iconRot.x + away * 0.5 + Math.sin(now * 0.6) * 0.04, iconRot.y + (1 - ie) * -2.2 + out * 1.4 - (1 - arrive) * 1.8 + spin, (1 - ie) * 0.4 + Math.sin(now * 0.5) * 0.02);
      if (caretMesh) caretMesh.visible = (now % 1.06) < 0.53 || away > 0.01 || !intro;
      if (introStart >= 0) stepClump(dt, away);
    } else {
      icon.visible = false; clump.mesh.visible = false;
    }
    bodies.forEach((b, i) => {
      const ang = flipAngle(b.flipAt);
      if (!b.flipped && now - b.flipAt > FLIP / 2) { b.flipped = true; paint(clump.mesh, clump.gc, i, b.accent); clump.mesh.instanceColor!.needsUpdate = true; clump.gc.needsUpdate = true; }
      tmpQ2.copy(b.q);
      if (ang) tmpQ2.premultiply(tmpQ.setFromAxisAngle(X, ang));
      dummy.position.copy(b.p);
      dummy.quaternion.copy(tmpQ2);
      dummy.scale.setScalar(iconScale * 0.5 * (introStart >= 0 ? 1 : 0.001));
      dummy.updateMatrix();
      clump.mesh.setMatrixAt(i, dummy.matrix);
    });
    clump.mesh.instanceMatrix.needsUpdate = true;

    /* drifting field */
    const scrollY = window.scrollY;
    let dirty = false;
    drifts.forEach((d, i) => {
      const depth = CAM_Z - d.z;
      const visH = 2 * depth * TAN, visW = visH * (W / H);
      const span = visH * 1.5;
      const k = visH / H;
      let y = d.y * span - scrollY * k * d.par * 0.6;
      y = ((y % span) + span) % span - span / 2;
      d.q.premultiply(tmpQ.setFromAxisAngle(d.axis, d.speed * dt));
      tmpQ2.copy(d.q);
      const ang = flipAngle(d.flipAt);
      if (ang) tmpQ2.premultiply(tmpQ.setFromAxisAngle(X, ang));
      if (!d.flipped && now - d.flipAt > FLIP / 2) { d.flipped = true; paint(drift.mesh, drift.gc, i, d.accent); dirty = true; }
      dummy.position.set(d.x * visW * 0.55, y, d.z);
      dummy.quaternion.copy(tmpQ2);
      dummy.scale.setScalar(d.s * (0.4 + 0.6 * easeIO(intro)));
      dummy.updateMatrix();
      drift.mesh.setMatrixAt(i, dummy.matrix);
    });
    drift.mesh.instanceMatrix.needsUpdate = true;
    if (dirty) { drift.mesh.instanceColor!.needsUpdate = true; drift.gc.needsUpdate = true; }

    /* window */
    const meetR = anchors.meet?.getBoundingClientRect();
    const themesR = anchors.themes?.getBoundingClientRect();
    const secR = anchors.themesSection?.getBoundingClientRect();
    if (meetR && themesR && secR) {
      const a = world(meetR), b = world(themesR);
      const t = clamp(1 - secR.top / H);
      const e = easeIO(t);
      const x = lerp(a.x, b.x, e), y = lerp(a.y, b.y, e), w = lerp(a.w, b.w, e), h = lerp(a.h, b.h, e);
      const cy = lerp(a.cy, b.cy, e);
      const vis = t > 0 ? b.vis || a.vis : a.vis;
      win.visible = vis;
      if (vis) {
        const pad = winMat.uniforms.uPad.value as number;
        win.position.set(x, y, 0);
        win.scale.set(w * pad, h * pad, 1);
        const mx = mouseActive ? mouse.x / W - 0.5 : 0, my = mouseActive ? mouse.y / H - 0.5 : 0;
        win.rotation.set(clamp(-(cy - 0.5) * 0.9, -0.55, 0.55) + my * 0.05, Math.sin(t * Math.PI) * -0.45 + mx * 0.06, Math.sin(t * Math.PI) * 0.04);
        const px = w / ((2 * CAM_Z * TAN) / H);
        winMat.uniforms.uSize.value.set(px, px / 1.6);
        winMat.uniforms.uRadius.value = px * 0.012;
        meetMix = Math.min(1, meetMix + dt / 1.3);
        let fromK: string, toK: string, mix: number;
        if (t < 1 && !o.journey.active) {
          const into = smooth(0.25, 0.85, t);
          if (into > 0) { fromK = meetMix > 0.5 ? meetTo : meetFrom; toK = o.journeyKeys[0]; mix = into; }
          else { fromK = meetFrom; toK = meetTo; mix = meetMix; }
        } else { fromK = o.journey.from; toK = o.journey.to; mix = o.journey.mix; }
        if (!ready.has(fromK)) void tex(fromK);
        if (!ready.has(toK)) void tex(toK);
        // Have the next look on the GPU before the scroll reaches it.
        const ahead = o.journeyKeys[Math.min(o.journeyKeys.length - 1, o.journeyKeys.indexOf(toK) + 1)];
        if (ahead && !textures.has(ahead)) void tex(ahead);
        lastUsed.set(fromK, now); lastUsed.set(toK, now);
        if (ready.size > RESIDENT) evict(new Set([fromK, toK, ahead, meetFrom, meetTo]));
        const tA = ready.get(fromK) ?? ready.get(toK) ?? blank, tB = ready.get(toK) ?? tA;
        winMat.uniforms.uA.value = tA; winMat.uniforms.uB.value = tB; winMat.uniforms.uMix.value = mix;
        winMat.uniforms.uOpacity.value = smooth(-0.1, 0.4, 1 - Math.abs(cy - 0.5)) * (tA === blank ? 0 : 1);
        winMat.uniforms.uTime.value = now;
      }
    }

    /* render */
    const wake = !!(rtScene && velA && velB && A);
    if (wake && !wakeOn) { for (const rt of [velA!, velB!]) { renderer.setRenderTarget(rt); renderer.clear(); } renderer.setRenderTarget(null); }
    wakeOn = wake;
    if (wake && rtScene && velA && velB) {
      velMat.uniforms.uPrev.value = velA.texture;
      velMat.uniforms.uMouse.value.set(mouse.x / W, 1 - mouse.y / H);
      velMat.uniforms.uDelta.value.set(mouseActive ? mouseVel.x : 0, mouseActive ? -mouseVel.y : 0);
      velMat.uniforms.uTime.value = now;
      renderer.setRenderTarget(velB);
      renderer.render(velScene, postCam);
      [velA, velB] = [velB, velA];
      renderer.setRenderTarget(rtScene);
      renderer.render(scene, camera);
      renderer.setRenderTarget(null);
      postMat.uniforms.uScene.value = rtScene.texture;
      postMat.uniforms.uVel.value = velA.texture;
      renderer.render(postScene, postCam);
    } else {
      renderer.render(scene, camera);
    }

    // If frames run long for a second or more, render fewer pixels; when they're quick again, come back up.
    frameAvg = lerp(frameAvg, dtMs, 0.05);
    slowFor = frameAvg > 22 ? slowFor + dtMs : 0;
    fastFor = frameAvg < 13 ? fastFor + dtMs : 0;
    if (slowFor > 1200 && dpr > 1) { dpr = Math.max(1, dpr - 0.25); slowFor = 0; resize(); }
    else if (fastFor > 5000 && dpr < maxDpr) { dpr = Math.min(maxDpr, dpr + 0.25); fastFor = 0; resize(); }
  };

  // Warm every shader up while the preloader holds the last 30%.
  win.visible = true; winMat.uniforms.uA.value = ready.get(first[0]) ?? blank; winMat.uniforms.uB.value = winMat.uniforms.uA.value;
  const t0 = performance.now();
  await renderer.compileAsync(scene, camera);
  await breathe();
  if (usePost) { renderer.compile(velScene, postCam); renderer.compile(postScene, postCam); await breathe(); }
  tick(0, 16);
  const spent = performance.now() - t0;
  if (spent < 250) await new Promise(r => setTimeout(r, 250 - spent));

  // Warm the browser cache with the rest of the screenshots, one at a time, without putting them on the GPU.
  const rest = o.journeyKeys.filter(k => !textures.has(k));
  const idle = (fn: () => void) => ('requestIdleCallback' in window ? (window as Window & { requestIdleCallback: (cb: () => void) => void }).requestIdleCallback(fn) : setTimeout(fn, 200));
  const pump = () => { const k = rest.shift(); if (k) fetch(urlOf(k), { priority: 'low' } as RequestInit).catch(() => {}).finally(() => idle(pump)); };
  idle(pump);

  return {
    tick, setTheme, startIntro, resize,
    scatter: () => { burstAt.set(W / 2, H / 2); burst = 1; spinVel = 9; },
    dispose: () => { renderer.dispose(); [keyMat, winMat, velMat, postMat].forEach((m: Material) => m.dispose()); },
  };
};

export type Stage = Awaited<ReturnType<typeof createStage>>;
