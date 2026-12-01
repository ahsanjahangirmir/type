// Functional check for the built site. Usage: node scripts/verify.mjs [url]
// Set PW_CHANNEL=chrome to drive an installed Chrome instead of Playwright's bundled Chromium.
import { chromium } from 'playwright';
import fs from 'node:fs/promises';

const url = (process.argv[2] || 'http://127.0.0.1:4400').replace(/\/$/, '');
const browser = await chromium.launch({ headless: true, channel: process.env.PW_CHANNEL || undefined, args: ['--ignore-gpu-blocklist'] });
const checks = [];
const failures = [];
const assert = (ok, label) => { checks.push({ label, pass: !!ok }); if (!ok) failures.push(label); };
const loaded = page => page.waitForFunction(() => document.documentElement.classList.contains('loaded'), null, { timeout: 20000 });

const page = await browser.newPage({ viewport: { width: 1440, height: 900 } });
const errors = [];
page.on('pageerror', e => errors.push(e.message));
page.on('console', m => { if (m.type() === 'error' && !/Failed to load resource/.test(m.text())) errors.push(m.text()); });
await page.goto(url);
await loaded(page);
assert(true, 'Preloader finishes and reveals the page');
assert(await page.evaluate(() => document.documentElement.classList.contains('gl-on')), 'The 3D stage starts (WebGL2)');
assert(await page.locator('h1').isVisible(), 'Hero headline is visible');

// Theme panel: every theme applies, is remembered, and the mode switch flips light and dark.
await page.locator('[data-theme-open]').click();
assert(await page.locator('[data-theme-panel]').isVisible(), 'Theme panel opens');
for (const id of ['plain', 'paper', 'sepia', 'slate', 'ink', 'graphite', 'glacier', 'rosewood']) {
  await page.locator(`[data-theme-panel] [data-set-theme="${id}"]`).click();
  assert(await page.evaluate(t => document.documentElement.dataset.theme === t && localStorage.getItem('type-site-theme') === t, id), `${id} theme applies and is saved`);
}
const before = await page.evaluate(() => document.documentElement.dataset.mode);
await page.locator('[data-theme-panel] [data-mode-toggle]').click();
assert(await page.evaluate(m => document.documentElement.dataset.mode !== m, before), 'Mode switch flips light and dark');
await page.keyboard.press('Escape');
assert(await page.locator('[data-theme-panel]').isHidden(), 'Escape closes the theme panel');
await page.locator('[data-theme-open]').click();
await page.locator('[data-theme-panel] [data-set-theme="ink"]').click();
await page.keyboard.press('Escape');
if (await page.evaluate(() => document.documentElement.dataset.mode) !== 'dark') { await page.locator('.try [data-mode-toggle]').click({ force: true }); }

// The theme journey borrows the page while you scroll through it, then gives it back.
const jt = await page.evaluate(() => { const s = document.querySelector('[data-stage="themes"]'); return { top: s.getBoundingClientRect().top + scrollY, h: s.offsetHeight }; });
await page.evaluate(v => scrollTo(0, v), jt.top + (jt.h - 900) * 0.36);
await page.waitForTimeout(900);
assert(await page.evaluate(() => document.documentElement.dataset.theme !== 'ink'), 'Theme journey re-themes the page while pinned');
await page.evaluate(v => scrollTo(0, v), jt.top + jt.h + 400);
await page.waitForTimeout(900);
assert(await page.evaluate(() => document.documentElement.dataset.theme === 'ink' && document.documentElement.dataset.mode === 'dark'), 'Leaving the journey restores the chosen theme');

// Writing demo
await page.locator('#writing').scrollIntoViewIfNeeded();
await page.locator('[data-demo-input]').click();
await page.keyboard.press('Meta+a');
await page.keyboard.press('Backspace');
await page.keyboard.type('# Hello\nSome **bold** words.');
assert((await page.locator('[data-demo-mirror] .para.h').count()) === 1, 'Demo renders a heading without its marker');
assert((await page.locator('[data-demo-mirror] b').innerText()) === 'bold', 'Demo renders bold text');
assert(/4 words/.test(await page.locator('[data-demo-stats]').innerText()), 'Demo counts words');
await page.locator('[data-demo-focus]').click();
assert(await page.locator('[data-demo]').evaluate(el => el.classList.contains('is-focus')), 'Focus toggle dims the other paragraphs');
await page.locator('.demo-controls [data-sound-toggle]').click();
assert((await page.locator('.nav [data-sound-toggle]').getAttribute('aria-pressed')) === 'true', 'Sound toggles stay in sync');
await page.locator('[data-profile="typewriter"]').click();
assert((await page.locator('[data-profile="typewriter"]').getAttribute('aria-checked')) === 'true', 'Sound profile can be chosen');

// Open Quickly
await page.locator('[data-quickly-input]').click();
await page.locator('[data-quickly-input]').fill('');
await page.keyboard.type('lighthouse');
await page.keyboard.press('Backspace');
await page.locator('[data-quickly-input]').fill('rainy');
await page.waitForTimeout(100);
assert(/A rainy Sunday/.test(await page.locator('[data-quickly-results]').innerText()), 'Open Quickly finds a page by a few letters');

// Fonts and files
await page.locator('[data-font="mono"]').click();
await page.waitForTimeout(400);
assert((await page.locator('[data-specimen-text]').getAttribute('data-font')) === 'mono', 'Font specimen switches');
const flipBtn = page.locator('[data-flip-toggle]');
await page.locator('.flip-card').scrollIntoViewIfNeeded();
await page.waitForTimeout(2200);
const flippedBefore = await flipBtn.getAttribute('aria-pressed');
await flipBtn.click();
await page.waitForTimeout(1400);
assert((await flipBtn.getAttribute('aria-pressed')) !== flippedBefore, 'Page card flips between view and Markdown');

assert((await page.locator(`a[href="https://github.com/ahsanjahangirmir/type"]`).count()) >= 4, 'GitHub links point at the repository');
for (const width of [360, 390, 768, 1024, 1440, 1920]) {
  await page.setViewportSize({ width, height: 900 });
  await page.waitForTimeout(900);
  assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), `No horizontal overflow at ${width}px`);
}

const reduced = await browser.newPage({ viewport: { width: 390, height: 844 }, reducedMotion: 'reduce' });
await reduced.goto(url);
await reduced.waitForFunction(() => document.documentElement.classList.contains('loaded'), null, { timeout: 10000 });
assert(await reduced.evaluate(() => !document.documentElement.classList.contains('gl-on')), 'Reduced motion skips the 3D stage');
assert(await reduced.locator('h1').isVisible(), 'Reduced motion headline is visible');
assert(await reduced.locator('.hero-icon-anchor .gl-fallback').isVisible(), 'Reduced motion shows the still icon');

const nojs = await browser.newPage({ javaScriptEnabled: false, viewport: { width: 390, height: 844 } });
await nojs.goto(url);
assert(await nojs.locator('h1').isVisible(), 'Without JavaScript the headline is visible');
assert(await nojs.locator('.preloader').isHidden(), 'Without JavaScript there is no preloader');
assert(await nojs.locator('a[href*="github.com"]').first().isVisible(), 'Without JavaScript the GitHub link works');

const res = await page.goto(`${url}/this-page-is-unwritten`);
assert(res.status() === 404, 'Missing pages return HTTP 404');
assert(/Nothing here/.test(await page.locator('h1').innerText()), 'The 404 page renders');
assert(errors.length === 0, 'No runtime errors');
await browser.close();
await fs.mkdir('.shots', { recursive: true });
await fs.writeFile('.shots/functional.json', JSON.stringify({ url, checks, errors, failures }, null, 2));
console.log(JSON.stringify({ passed: checks.length - failures.length, total: checks.length, failures, errors }, null, 2));
if (failures.length) process.exitCode = 1;
