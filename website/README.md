# Type product page

The single-page site for Type, the native Mac writing app. It is a scroll-driven 3D journey: the app icon floats in a field of keycaps, the page re-themes itself through all sixteen of Type's looks, and each section shows a real feature, either live in the browser or as a capture from the app. The primary action opens https://github.com/ahsanjahangirmir/type.

Live: https://type-product-page.vercel.app

## Stack

- **Astro 7**, built as a static site. Stylesheets are inlined (`build.inlineStylesheets: "always"`), so the first paint waits on no CSS request.
- **three.js** for the stage. It is a separate chunk, loaded after the fonts on desktop and after the first paint on phones. It needs WebGL2; without it the page uses still images.
- **GSAP 3.15** (ScrollTrigger, SplitText, ScrambleText, CustomEase) and **Lenis** for smooth scrolling.
- Fonts come from `@fontsource-variable`: **Fraunces** for display and the page, **Geist** for the interface, **Geist Mono** for code. All are SIL OFL.

## Layout

| Path | What it holds |
| --- | --- |
| `src/pages/index.astro` | The page: markup and copy for every section |
| `src/pages/404.astro` | The not-found page |
| `src/layouts/Base.astro` | Head, meta, theme bootstrap, the WebGL canvas, the nav and theme panel |
| `src/data/site.ts` | Themes and their colors, board cards, Open Quickly pages, the small-things list |
| `src/styles/site.css` | All styles. Theme colors are registered `@property` values, so a theme change crossfades |
| `src/scripts/main.ts` | Boot: the preloader, Lenis, loading the stage, and wiring each section |
| `src/scripts/gl.ts` | The 3D stage: icon, keycap physics, background field, the window plane, post-processing |
| `src/scripts/sections.ts` | Scroll choreography for the theme journey, outline, boards, diagrams, Open Quickly, fonts, files, film |
| `src/scripts/demo.ts` | The live editor in "Try it" |
| `src/scripts/sound.ts` | Type's typing sounds, ported from `TypingSounds.swift` and synthesized in Web Audio |
| `src/scripts/theme.ts` | The theme panel. The choice is saved in `localStorage` |
| `src/scripts/text.ts` | Split-text reveals and scrambled labels |
| `public/models/type-icon.glb` | The app icon as a 3D model, made in Blender |
| `public/media/themes/` | The editor in each of the 16 theme looks, used as textures on the window plane (2400 wide, and 1200 for phones) |
| `public/media/shots/` | Feature captures at 2400 and 1200 pixels wide |
| `public/media/film/` | The product film, its poster, and a muted teaser |

## Develop

```sh
cd website
npm ci
npm run dev -- --background      # astro dev status | logs | stop
```

## Check

```sh
npm run check
npm run build
npm run preview -- --host 127.0.0.1 --port 4400
PW_CHANNEL=chrome node scripts/verify.mjs http://127.0.0.1:4400
```

`verify.mjs` runs 40-odd functional checks in a real browser and writes them to `.shots/functional.json`. The checks cover:

- the preloader and the 3D stage
- every theme and both modes, and the journey giving the visitor's theme back
- the live editor and the sound toggle
- Open Quickly, fonts and the file flip
- horizontal overflow from 360 to 1920 pixels wide
- reduced motion, no JavaScript, and the 404 page

`PW_CHANNEL=chrome` drives the installed Google Chrome. Leave it out to use Playwright's own Chromium.

For Lighthouse, run it against the preview or the live site:

```sh
CHROME_PATH="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
  npx -y lighthouse@12 https://type-product-page.vercel.app --form-factor=mobile --output=json --output-path=./lh-mobile.json
```

Scores and notes are in `QA.md`.

## Performance rules

- The stage renders at full device resolution, up to 2× and about 6.3 million pixels, so the app captures on the window stay as sharp as the page. If frames run long for more than a second it steps down by 0.25× (never below 1×), and steps back up after five smooth seconds.
- The fluid wake and its extra render passes run only while the icon is on stage. Elsewhere the scene renders in a single pass.
- Phones and touch screens (`lite`) skip post-processing, use fewer keycaps, and load the stage after the page is visible and idle.
- Setup work yields to the browser between steps, and shaders compile before the first frame, so nothing blocks input for long.
- Theme textures are decoded off the main thread before they reach the GPU. At most six stay on the GPU, the next theme is fetched ahead of the scroll, and the rest are warmed in the HTTP cache at low priority.
- Nothing keeps a permanent compositing layer: no `will-change` on split text or cards, shadows are `box-shadow` instead of `drop-shadow` filters, and there is no full-screen blend overlay. During the theme journey the colors switch at once and only the page background fades, so Safari does not re-run style for every element on each frame.
- Media is WebP with `srcset`, and below-the-fold images are lazy. The film loads only when its section comes near.
- With reduced motion: no smooth scrolling, no 3D, and every reveal is shown at once.

## Deploy

The site deploys from this folder with the Vercel CLI. Git deployments are off, and the GitHub repository is not connected to the Vercel project. Only `website/` is uploaded.

```sh
vercel deploy --yes --prod \
  --build-env SITE_URL=https://type-product-page.vercel.app \
  --meta githubCommitRef=feat/type-product-site \
  --meta githubCommitSha=$(git rev-parse HEAD)
```

`SITE_URL` sets the canonical, Open Graph and sitemap URLs. Each production deploy keeps the previous one, so `vercel rollback` can restore it.

Search indexing is off on every deployment through the `X-Robots-Tag` header in `vercel.json`. Non-production builds also add a robots meta tag. Lighthouse's SEO score is low because of this, on purpose.

## Media

All captures come from a scratch build of Type with its own bundle identifier and preferences domain, pointed at a throwaway library that holds only sample writing. The real library and the real app's preferences were never opened. The writing in every capture is original sample prose: no user writing, testimonials or usage numbers. Type itself is MIT licensed (see `LICENSE` in the repository root); the site's "free and open source" wording relies on that.
