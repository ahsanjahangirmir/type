# Type product page: design

## Brief

Type is a free, open source, native Mac writing app. The page should make a visitor want to write in it, and show how much it can do without reading like a feature list. The primary action is the GitHub repository. It is one page plus a 404: no waitlist, no invented testimonials, no download counts, no paid tiers.

The second version (December 2026) adds everything that shipped after the first page:

- eight themes, each with a light and a dark look
- outlining: fold, zoom and move
- boards
- Mermaid diagrams
- Open Quickly, page links, and back and forward
- custom fonts
- tables, comments and link suggestions

It also uses the real app icon. The user asked for a fun, immersive 3D experience on the level of lusion.co, a product film, and good Lighthouse scores.

## Concept: the theme journey

Writing in Type means choosing the room you write in. The page becomes those rooms. The visitor scrolls through all sixteen looks, and the whole page (background, ink, accent, selection) changes with each one. Afterwards the page goes back to the visitor's own choice, which they can change at any time from the nav.

- **Signature moment:** a pinned scroll where a 3D window carries the editor through every theme. Each look wipes into the next along a diagonal seam lit in the accent color, and the page around it re-themes in step.
- **Feeling:** play first, then calm. The keycaps are a toy, and the writing surface is quiet.
- **Motion verb:** settle. Things arrive with weight and come to rest.

## References

The site borrows lusion.co's motion recipe, read frame by frame. It borrows none of their assets or layouts:

- **Eases:** a house ease `cubic-bezier(0.35, 0, 0, 1)` for big moves, and `(0.4, 0, 0.1, 1)` for interface.
- **Text:** headings rise word by word from under a mask, rotated 15° (1.0s, 0.05s stagger). Short words go by character (0.9s, 0.033s).
- **Scramble:** labels scramble at about forty characters a second.
- **Preloader:** an honest counter, never faster than 100% a second, with the last 30% reserved for shader compilation.
- **Physics:** spring k=40, damping 0.2 per second, restitution 0.8.
- **Fluid wake:** a quarter-resolution velocity buffer that decays at 0.975, with curl noise and a slight RGB split.
- **Scroll:** Lenis at lerp 0.2.

## System

- **Color.** Every theme is a set of CSS custom properties per `html[data-theme][data-mode]`: page, sidebar, ink, muted, accent, selection, highlight, code and rule. The values come from Type's own theme definitions in `src/data/site.ts`. They are registered with `@property`, so a theme change crossfades over 0.9 seconds instead of snapping.
- **Type.** Fraunces (variable, with optical size) for display and for the page. Geist for the interface. Geist Mono for Markdown and code. Display tracking is -0.03 to -0.045em. Body text is 16–18px.
- **Shape.** Media has a 12–16px radius and controls are pills. App captures keep their native window corners.
- **Grid.** Twelve columns with 24–64px gutters. At 1080px and below, the pinned sections become a single column. At 760px and below, phones get their own compositions.

## The page

1. **Preloader.** The counter rolls up and the bar becomes a caret. The caret blinks three times, then opens into the page as a rotating aperture.
2. **Hero, "Room to write."** The 3D app icon floats in a clump of keycaps. The keycaps push away from the cursor, click when they collide, and burst when clicked. Behind them, keycaps drift through the fog.
3. **Meet.** The icon recedes, and a 3D window settles over a real capture, with callouts for the sidebar, the toolbar and the stats.
4. **Themes.** The pinned journey through all sixteen looks, with names, a progress rail and a light/dark note.
5. **Try it.** A live editor. Markdown symbols show only on the current paragraph, letters fade in, and the caret glides. It has typewriter and focus modes, a word count, and Type's real typing sounds. It types the opening lines by itself until the visitor takes over.
6. **Writing.** The format bar, focus mode, and the six sound profiles, which can be previewed.
7. **Structure.** A scrubbed outline that folds, zooms into an item, and moves a line, synced with the app captures.
8. **Boards.** A Markdown list FLIPs into board columns, and a card is dragged across.
9. **Diagrams.** An SVG morphs from a flowchart to a mind map to a timeline while its Mermaid source types itself.
10. **Library.** A working Open Quickly with fuzzy search, plus search, link previews, and back and forward.
11. **Fonts.** A live specimen switch and a fanned deck of captures.
12. **Files.** A page flips to show the `.md` behind it, followed by tables, comments, link suggestions and small details.
13. **Film.** A muted teaser loops. Play starts the full cut with sound.
14. **Finale.** The icon turns to face the visitor, followed by "Writing is for everyone" and the GitHub link.

## The 3D stage

The stage is one fixed WebGL2 canvas behind the page. It holds:

- the app icon, modeled in Blender and exported as GLB, with its caret blinking
- instanced keycaps that carry real glyphs from a canvas atlas
- the window plane, with a dissolve shader, rounded corners and a shadow
- post-processing while the icon is on stage: MSAA, a velocity buffer for the wake, and an RGB split

Each section's anchor element tells the stage where its objects should sit, so the layout stays in CSS. If WebGL2 is missing, the stage fails, or reduced motion is on, the page uses still images and nothing else changes.

## Sound and film

The typing sounds are a direct port of `TypingSounds.swift`: the same voices, the same seeded noise, and four variations of each key. They play only after the visitor turns sound on.

The film was built with HyperFrames:

- an upbeat generated beat with Type's key sounds over it
- morphing transitions between features
- 1080p in WebM and MP4, plus a 720p cut for phones

On the page it autoplays as a muted teaser, and Play starts the full film with sound.

## Accessibility and performance

- Every heading split into pieces keeps its full text as an accessible label.
- Every control is a real button or radio and shows its state with `aria-pressed` or `aria-checked`.
- Focus is visible everywhere, and Escape closes the theme panel.
- Reduced motion turns off smooth scrolling, pinning and the 3D stage, and shows everything at once.
- Without JavaScript the page reads top to bottom with still images.

The budgets for setup work, stage resolution and media are in `website/README.md`, and the results are in `website/QA.md`.

## Capture safety

App captures come from a scratch build of the current source, kept in a session scratch folder. It has its own bundle identifier (`com.ajm.type.sitecapture`) and its own preferences domain, with `libraryPath` pointed at a throwaway library of original sample prose.

The installed Type, the real library at `~/Documents/Type`, and the `com.ajm.type` preferences are never opened, launched or written. A running copy of Type is never quit. Every published capture was inspected, and none contains user writing.

## Delivery

- The website lives in `website/` on `feat/type-product-site`. It deploys with the Vercel CLI to the `type-product-page` project at https://type-product-page.vercel.app.
- Git deployments are off, and search indexing stays off.
- Production deploys keep the previous version available for rollback.
- The product README for the app repository goes through its own pull request against `main`.
