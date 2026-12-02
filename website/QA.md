# Type product page: QA

Version 2 (the theme journey), checked December 2, 2026 on `feat/type-product-site`. The local checks ran against the production build served at `127.0.0.1:4400`; the live checks ran against https://type-product-page.vercel.app.

## Results

| Check | Result |
| --- | --- |
| `npm run check` | 0 errors, 0 warnings, 0 hints |
| `npm run build` | Passes |
| `scripts/verify.mjs`, local | 41 of 41 pass |
| `scripts/verify.mjs`, live | 41 of 41 pass |
| Live headers | `X-Robots-Tag: noindex, nofollow` on every page; media cached for a day with a week of stale-while-revalidate; `/_astro/` cached for a year as immutable |

### Lighthouse 12, live site, two runs each

| | Performance | Accessibility | Best practices | SEO | LCP | CLS | TBT |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Mobile | 99, 100 | 100, 100 | 100, 100 | 69 | 1.9 s, 1.0 s | 0.006 | 0–60 ms |
| Desktop | 100, 100 | 100, 97 | 100, 100 | 69 | 0.4 s, 0.3 s | 0.025 | 0 ms |

- SEO is low on purpose: indexing is off until launch, and that is the only failing SEO audit.
- The one desktop accessibility run at 97 sampled the hero's small label halfway through its fade-in. At rest the label passes contrast, and the other three runs score 100.
- The same day, before the last two fixes below, the live scores were mobile 92 (LCP 3.3 s, CLS 0.037) and desktop 98 (CLS 0.055).

### Scroll smoothness

Measured by scrolling the whole page with frame times taken from `requestAnimationFrame`. The screen is a 1512×982 viewport at 2× on an M4 Pro.

| Engine | Frames | Average | 95th percentile | Frames over 20 ms |
| --- | --- | --- | --- | --- |
| Chrome, headed, 120 Hz, before | | 8.4 ms | 9.2 ms | 4 |
| Chrome, headed, 120 Hz, after | 10,313 | 8.3 ms | 9.9 ms | **0** (max 18 ms) |
| WebKit, headed, 60 Hz, before | | | | 158 (max 275 ms) |
| WebKit, headed, 60 Hz, after | 4,112 | 16.7 ms | 19 ms | **40** (max 106 ms, one frame at load) |

In WebKit, the remaining long frames fall at theme changes in the journey (about one frame per change, under 35 ms) and in the first sections. From Structure to the footer there is one frame over 20 ms.

### Clipped text

A script walks every text run on the page and reports any run cut off by an ancestor. It ran at 1512×982 at 2× and at 390×844 at 3×. What it still reports is expected:

- outline paragraphs while they fold
- finale letters before they rise
- the sound toggle's label, which is visually hidden on phones on purpose

Every heading it once flagged ("try", "page", "forward.", "Yours.") was checked in close crops at both sizes, and none is clipped.

## What changed in this pass, and why

Feedback on the first deploy: the assets looked low quality, scrolling lagged, some text was clipped, and the outline image was squashed.

| Problem | Cause | Fix |
| --- | --- | --- |
| Soft, low-quality media | The stage rendered at no more than 1.5× (and adapted down to 0.75×), the media were heavily compressed 1600-pixel WebPs, and a grain overlay sat over everything | Full device resolution up to 2×, never adapting below 1×. Media re-encoded at 2400 px (1200 px for phones and `srcset`) from 2880-pixel captures. The grain overlay is removed. Textures sample with exact gradients, so the window stays sharp while it tilts |
| Laggy scroll, worst in Safari | Permanent `will-change` layers on every split word, `drop-shadow` filters on large images, every themed property re-running style on every frame during the journey, a full-screen blend overlay, and wake post-processing running everywhere | No permanent layers, `box-shadow` instead of filters, theme colors that switch at once during the journey (only the background fades), no overlay, a single render pass when the icon is off stage, textures decoded before upload with at most six on the GPU, and direct scrubs |
| Clipped letters ("y" in "try", "g" in "page") | The masks behind the rising headings clipped at the line box, and Fraunces' descenders reach below it | Masks get padding for ascenders and descenders, offset by a matching negative margin |
| Squashed outline image | A width with no `height: auto` against the image's height attribute | `height: auto` on every image and video |
| Layout shift on load | The preloader's aperture grew as an element | The aperture is a clip path; CLS went from about 0.05 to 0.005 |
| Slow simulated LCP on phones | The film poster downloaded at once and competed with the hero | The poster loads when the film section comes near |

The visual review also fixed:

- the meet callouts, which were see-through and lingered over the moving window
- a blotchy theme wipe, now a clean diagonal seam
- a low-contrast film button
- text under the nav while scrolling
- an outline page with empty space on phones
- the font switch's shape when it wraps
- hero side text that lost contrast over passing keycaps

## Media

| Media | Format |
| --- | --- |
| Theme textures and feature captures | 2400×1500 WebP at quality 90, plus 1200-pixel versions at 88 |
| Film | 1080p60 WebM (VP9 and Opus) and MP4 (H.264 and AAC), each about 11.8 MB, loudness −14 LUFS |
| Film for phones | 720p30 MP4 (4.75 MB) |
| Teaser | 6.8 s silent 720p60 loop |
| Icon model | Blender GLB, 346 KB, 12,464 triangles |

Every capture comes from a scratch build with its own bundle identifier, preferences domain and throwaway library. None contains user writing.

## Reproduce

```sh
npm run check && npm run build
npm run preview -- --host 127.0.0.1 --port 4400
PW_CHANNEL=chrome node scripts/verify.mjs http://127.0.0.1:4400
CHROME_PATH="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
  npx -y lighthouse@12 https://type-product-page.vercel.app --form-factor=mobile --output=json --output-path=./lh-mobile.json
```

## Deployment

Production deploys come from `website/` with the Vercel CLI to the `type-product-page` project, with `SITE_URL` set to the stable address. The previous deployment stays available for `vercel rollback`. `.vercelignore` keeps the QA scripts, notes, evidence folders, `node_modules` and the local Vercel link out of the upload. Its `scripts` rule is anchored to the site root, so `src/scripts` is uploaded.
