<div align="center">

<img src="docs/media/icon.png" width="128" height="128" alt="The Type app icon: a dark serif T beside a blue text caret on a frosted white tile">

# Type

**Room to write.** A calm, native Markdown writing app for macOS 26.

[![Platform: macOS 26+](https://img.shields.io/badge/platform-macOS_26%2B-111111?logo=apple&logoColor=white)](#requirements)
[![Language: Swift](https://img.shields.io/badge/language-Swift-F05138?logo=swift&logoColor=white)](#project-layout)
[![UI: SwiftUI and AppKit](https://img.shields.io/badge/UI-SwiftUI_%2B_AppKit-0A84FF)](#how-it-works)
[![Files: plain Markdown](https://img.shields.io/badge/files-plain_Markdown-555555?logo=markdown&logoColor=white)](#your-files)
[![License: MIT](https://img.shields.io/badge/license-MIT-2EA043)](LICENSE)

[Website](https://type-product-page.vercel.app) · [Build from source](#build-from-source) · [Screenshots](#screenshots) · [Keyboard shortcuts](#keyboard-shortcuts)

</div>

<br>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/media/hero-dark.webp">
  <source media="(prefers-color-scheme: light)" srcset="docs/media/hero-light.webp">
  <img src="docs/media/hero-light.webp" width="100%" alt="Type's library window in the Paper theme: a sidebar of notebooks and pages on the left, and a page titled “A little room to think” with bold and italic text, a quote, a checklist, a page link and a word count pill">
</picture>

## Why Type

Type gives you a quiet page and gets out of the way. What you write looks finished while you write it: headings, quotes, lists, checklists and tables are drawn formatted, and Markdown symbols stay out of sight. Underneath, every page is a plain Markdown file in a folder you choose, so your writing opens in any editor, syncs with whatever you already use, and doesn't depend on Type. When a piece grows, Type grows with it: fold and zoom into sections, lay a list out as a board, draw a diagram, and link pages to each other. It's built natively for macOS 26 with SwiftUI, AppKit and Liquid Glass. There's no account and no sign-in, and Type makes no network requests of its own.

## Highlights

### Writing

- **What you see is what you get.** Bold, italic, strikethrough, highlight, code, links, quotes, lists, checklists, tables, images and dividers are drawn formatted. Markdown you type, like `#`, `**` or `==`, stays plain text and is saved escaped. The exception is the start of a line, where `- `, `1. ` and `[] ` begin a list or a checklist.
- **Formatting without the toolbar.** Select text and a glass format bar floats above it. Type <kbd>/</kbd> on an empty line for the slash menu, or over a selection for the Format menu. The usual shortcuts work too: <kbd>⌘B</kbd>, <kbd>⌘I</kbd>, <kbd>⌘K</kbd>, <kbd>⌘1</kbd>–<kbd>⌘3</kbd>.
- **Focus mode** (<kbd>⇧⌘F</kbd>) dims everything but the paragraph you're in. **Typewriter scrolling** (<kbd>⌃⌘T</kbd>) keeps the line you're writing in the middle of the window.
- **Smooth typing.** The caret glides to each new position and letters fade in and out. It turns off when Reduce Motion is on.
- **Typing sounds** (<kbd>⌥⌘S</kbd>): six synthesized sets of key sounds, from Mechanical to Typewriter with a return bell.
- **Smart typing**: curly quotes, em dashes, ellipses and arrows as you type.
- **Comments** (<kbd>⇧⌘M</kbd>): private notes on the page, left out of word counts and exports.
- **Statistics and goals**: words, characters and reading time in a glass pill (<kbd>⌃⌘W</kbd>), and a word goal for each page with a progress ring.

### Themes & fonts

- **Eight themes, each with a Light and a Dark look**: Plain (the macOS page, in your accent colour), Paper, Sepia, Slate, Ink, Graphite, Glacier and Rosewood. Each one sets every colour on the page, from links, checkboxes and quote bars to highlights, code and the selection. Tests check that body text keeps a contrast of 7:1 or more and that secondary text and links keep 4.5:1.
- **A Fonts panel** in the toolbar with separate Body, Headings and Code fonts. Font names are set in their own typefaces. Use <kbd>↑</kbd>/<kbd>↓</kbd> to try fonts live on the page, <kbd>Return</kbd> to keep one and <kbd>Esc</kbd> to go back. Star your favourites and cycle through them with <kbd>⌃⌥←</kbd>/<kbd>⌃⌥→</kbd>.
- **Your own font catalogue.** Point Type at a folder of font families and it sorts them into Serif, Sans, Mono, Display and Script. It loads them for itself only: nothing is installed and the folder is never changed.
- **Typography settings**: body weight (Light, Regular or Medium), text size, line height, paragraph spacing, text width, right-to-left writing, and caret and selection colours.

### Structure

- **Outline** (<kbd>⌥⌘O</kbd>): a glass card listing the page's headings and the pages that link to it. Headings also appear as dashes along the right edge. The dashes grow under the pointer, and a click jumps to the heading.
- **Fold** a section or a list item from the chevron in the margin, or with <kbd>⌥⌘←</kbd>/<kbd>⌥⌘→</kbd>. A folded line shows a small “⋯ 12 lines” capsule.
- **Zoom** into a section (<kbd>⌥⌘↩</kbd>) or click a bullet to zoom into that list item. Breadcrumbs lead back out, and <kbd>Esc</kbd> steps out one level.
- **Move blocks** with <kbd>⌥⌘↑</kbd>/<kbd>⌥⌘↓</kbd>. A section, a list item and its children, or a paragraph moves past its neighbour as one undo step.
- **Boards.** A `<!-- board -->` line above a nested list (or the `/board` command) draws it as columns of cards. You can drag cards, edit them in place, tick them off and fold their details. In the file, it stays an ordinary Markdown list.
- **Diagrams.** A ` ```mermaid ` block becomes a diagram drawn in the page's font and theme colours. `/diagram` opens an editor with the code beside a live preview, with flowchart, sequence, mind map and timeline examples to start from.
- **Tables and checklists.** Tables show as a grid with aligned columns, and <kbd>Tab</kbd> moves between cells. Checkboxes tick with a click.

### Library & navigation

- **Notebooks and pages** in a glass sidebar. A notebook is a folder and a page is a Markdown file. <kbd>⌘N</kbd> makes a new page and <kbd>⇧⌘N</kbd> a new notebook.
- **Search every page** (<kbd>⌥⌘F</kbd>) by title and text. Results are grouped by notebook and show the line around each match. Opening a result highlights every match on the page and marks them on the hairline scroll bar.
- **Open Quickly** (<kbd>⇧⌘O</kbd>) finds any page by fuzzy match, or a heading on a page with `page#heading`.
- **Page links.** Typing `[[` suggests pages, and resting the pointer on a link shows a preview of its page. <kbd>⌘</kbd>-click follows a link. When you rename a page, Type offers to update the links that point to it.
- **Back and forward** (<kbd>⌘[</kbd>/<kbd>⌘]</kbd>) return you to the page, caret and scroll position you left.

### Your files

- **Plain Markdown in a folder you choose** (`~/Documents/Type` by default). Notebooks are folders and pages are `.md` files, so you can sync the library with iCloud Drive or open it in other apps.
- **Saving is automatic.** If another app changes a page while you have unsaved edits, Type keeps your version and saves the other one beside it as a conflict copy.
- **The file holds only your writing.** Folds, zoom and a board's collapsed columns are kept by Type and never written to the file.
- **Import and export.** Type opens Markdown, plain text, RTF and Word files, and exports to PDF, HTML, Word, RTF, Markdown and plain text. Exports include your diagrams and boards.
- **Standalone documents** opened from Finder get the full macOS document model: Open Recent, autosave, Versions and crash recovery.

## Keyboard shortcuts

The ones you'll use most. The menu bar lists the rest.

| Action | Keys | Action | Keys |
| --- | --- | --- | --- |
| New page | <kbd>⌘N</kbd> | New notebook | <kbd>⇧⌘N</kbd> |
| Search all pages | <kbd>⌥⌘F</kbd> | Open Quickly | <kbd>⇧⌘O</kbd> |
| Back / Forward | <kbd>⌘[</kbd> / <kbd>⌘]</kbd> | Find / Find and Replace | <kbd>⌘F</kbd> / <kbd>⌥⇧⌘F</kbd> |
| Bold / Italic | <kbd>⌘B</kbd> / <kbd>⌘I</kbd> | Strikethrough | <kbd>⇧⌘X</kbd> |
| Highlight | <kbd>⇧⌘H</kbd> | Inline code | <kbd>⇧⌘E</kbd> |
| Link | <kbd>⌘K</kbd> | Heading 1–3 / Body text | <kbd>⌘1</kbd>–<kbd>⌘3</kbd> / <kbd>⌥⌘0</kbd> |
| Bulleted / Numbered list | <kbd>⇧⌘8</kbd> / <kbd>⇧⌘7</kbd> | Checklist / Quote | <kbd>⇧⌘9</kbd> / <kbd>⇧⌘'</kbd> |
| Comment | <kbd>⇧⌘M</kbd> | Code block | <kbd>⌥⌘C</kbd> |
| Fold / Unfold | <kbd>⌥⌘←</kbd> / <kbd>⌥⌘→</kbd> | Fold all / Unfold all | <kbd>⌥⇧⌘←</kbd> / <kbd>⌥⇧⌘→</kbd> |
| Zoom into section | <kbd>⌥⌘↩</kbd> (<kbd>Esc</kbd> steps out) | Move block up / down | <kbd>⌥⌘↑</kbd> / <kbd>⌥⌘↓</kbd> |
| Focus mode | <kbd>⇧⌘F</kbd> | Typewriter scrolling | <kbd>⌃⌘T</kbd> |
| Typing sounds | <kbd>⌥⌘S</kbd> | Statistics | <kbd>⌃⌘W</kbd> |
| Outline | <kbd>⌥⌘O</kbd> | Sidebar | <kbd>⌃⌘S</kbd> |
| Next / previous font | <kbd>⌃⌥→</kbd> / <kbd>⌃⌥←</kbd> | Zoom in / out / actual size | <kbd>⌘=</kbd> / <kbd>⌘-</kbd> / <kbd>⌘0</kbd> |
| Print | <kbd>⌘P</kbd> | Move page to Trash (in the page list) | <kbd>⌘⌫</kbd> |

Inside a board, <kbd>⌥⌘</kbd> with an arrow key moves the card you're editing. In Open Quickly, <kbd>⌘↩</kbd> opens the page in a new window.

## Screenshots

<img src="docs/media/themes.webp" width="100%" alt="The same page in all eight themes, each tile split diagonally into its Light look at the upper left and its Dark look at the lower right. Top row: Plain, Paper, Sepia, Slate. Bottom row: Ink, Graphite, Glacier, Rosewood.">

<p align="center"><sub>Eight themes. Each tile shows a theme's Light look (upper left) and its Dark look (lower right).</sub></p>

<table>
  <tr>
    <td width="50%"><img src="docs/media/board.webp" width="390" alt="A page titled Spring launch with a board of four columns, Ideas, Writing, Editing and Done, holding cards with checkboxes"><br><sub><b>Boards.</b> A nested list under a <code>&lt;!-- board --&gt;</code> line, drawn as columns of cards.</sub></td>
    <td width="50%"><img src="docs/media/diagram.webp" width="390" alt="A Mermaid mind map titled Story map drawn on a page in the dark Rosewood theme, with rounded nodes around a central circle labelled The keeper"><br><sub><b>Diagrams.</b> A Mermaid mind map, drawn in the Rosewood theme's colours.</sub></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/media/outline-fold.webp" width="390" alt="A page titled The keeper with its first two sections folded, each heading followed by a small capsule counting its hidden lines"><br><sub><b>Folding.</b> Folded sections leave a small capsule that counts the hidden lines.</sub></td>
    <td width="50%"><img src="docs/media/zoom.webp" width="390" alt="A page zoomed into a single list item, with breadcrumbs reading Reading list, Novels, The quiet ones above it"><br><sub><b>Zoom.</b> Zoomed into one list item, with breadcrumbs back out.</sub></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/media/focus.webp" width="390" alt="Focus mode in the dark Ink theme: every paragraph is dimmed except the one being edited, with the floating format bar above a selection"><br><sub><b>Focus mode.</b> In the Ink theme, with the format bar over a selection.</sub></td>
    <td width="50%"><img src="docs/media/open-quickly.webp" width="390" alt="The Open Quickly panel over a page, listing pages from two notebooks that match the letters typed"><br><sub><b>Open Quickly.</b> Finds any page or heading by fuzzy match.</sub></td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/media/search.webp" width="390" alt="Sidebar search for the word rain, with matching pages grouped by notebook and the matches highlighted in a line from each page"><br><sub><b>Library search.</b> Matches are grouped by notebook and marked on the scroll bar.</sub></td>
    <td width="50%"><img src="docs/media/page-link.webp" width="390" alt="The pointer resting on a link to the page Reading list, showing a preview card with that page's opening lines"><br><sub><b>Page links.</b> Resting on a link previews the page it points to.</sub></td>
  </tr>
</table>

## Getting started

### Requirements

- macOS 26 or later
- Xcode 26
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

### Build from source

There's no prebuilt download yet, so build Type yourself:

```sh
git clone https://github.com/ahsanjahangirmir/type.git
cd type
xcodegen generate
xcodebuild -project Type.xcodeproj -scheme Type -configuration Release -derivedDataPath build build
open build/Build/Products/Release/Type.app
```

The project signs the app ad hoc, so you don't need an Apple developer account to build it. On first launch Type creates its library at `~/Documents/Type`, with a Welcome page in a Getting Started notebook. You can move the library in Settings ▸ General.

### Run the tests

```sh
xcodebuild -project Type.xcodeproj -scheme Type -derivedDataPath build test
```

The app that hosts the tests uses a temporary library and never saves preferences, so running them can't touch your notes. To also render the editor to PNGs for a visual check, put `TEST_RUNNER_TYPE_SNAPSHOT_DIR=/some/dir` in front of that command.

The app icon is generated by `swift scripts/make-icon.swift <dir>`.

## Feature reference

Everything Type does, in detail.

<details>
<summary><b>Writing and formatting</b></summary>

- **What you see is what you get**: pages are stored as plain Markdown, but the editor never shows Markdown syntax. Headings, bold/italic, strikethrough, highlight, inline and fenced code, links (⌘-click to open), images, quotes, nested lists, checklists, tables and dividers are drawn formatted. Bullets become •, checklists become clickable checkboxes, quotes get an accent bar and dividers become hairlines.
- **Typed characters stay literal**: `#`, `*`, `==` and the like stay text (they're saved as Markdown escapes such as `\*`), so structure comes from the slash menu, the format bar and shortcuts. The exception is the start of a line: a space after `-`, `*` or `1.` starts a list item, and a space after `[]`, `[ ]` or `[x]` starts a checklist item. ⌘Z right after brings back exactly what you typed.
- Typing at the end of formatted text continues the formatting, and spaces or Return there never expose markers. Plain text pasted from other apps is literal; copying inside Type keeps formatting, and copying to other apps gives clean text.
- **Formatting that nests cleanly**: ⌘B, ⌘I, strikethrough, highlight and code toggle on and off without exposing Markdown. They work per line and per table cell, never wrap a heading or list prefix, merge with or split existing formatting, and work inside words (`I*ncome*`). With nothing selected they apply to the next text you type, like a word processor.
- **Format bar**: selecting text shows a glass bar above it with the text style, bold, italic, strikethrough, highlight, link, the three list types and quote. Bold, italic, strikethrough and highlight light up when the whole selection already has them.
- **Slash menu**: type `/` on an empty line to insert headings, lists, checklists, quotes, code blocks, tables, boards, images, diagrams, dividers, comments or today's date. Select some text and type `/` for the **Format menu**: Text (clears formatting), Bold, Italic, Strikethrough, Highlight, Inline Code, Link, headings, quote and lists, with checkmarks on formats the selection already has. Type to filter, ↑/↓ and Return to apply, Esc to close. If nothing in the Format menu matches what you type, the menu closes and your typing replaces the selection. Near the bottom of the window either menu opens above the text.
- **Links** (⌘K): a popover to add, edit or remove the link at the selection.
- **Smart typing**: curly quotes, `--` → —, `...` → …, `->` → →, `=>` → ⇒, `<-` → ←, and optional auto-capitalization. It's off inside code and comments. Each one can be turned off in Settings ▸ Writing.
- **Smooth typing** (Settings ▸ Typography ▸ Cursor): the caret glides to each new position, typed letters fade in and deleted letters fade out. The caret is always the height of the text, whatever the line spacing. Turned off when Reduce Motion is on.

</details>

<details>
<summary><b>Lists, tables, images and comments</b></summary>

- **Lists**: indented from the body text with hanging wrapped lines; each nesting level steps in further. Return continues bullets, numbers and checklists (with renumbering), Return on an empty item ends the list, and Tab/⇧Tab indent and outdent.
- **Tables**: shown as a grid with aligned columns; rows of any length line up. Tab / ⇧Tab move between cells, Return adds a row (Return on an empty last row ends the table), and the right-click Table menu inserts or deletes rows and columns.
- **Images**: paste a screenshot (⌘V), drop image files, or use Insert Image… (⇧⌘I). They're saved next to the page (`<Notebook>/.assets/`) and shown inline with rounded corners. Drag the edge or corner handle to resize; double-click to open in Preview. The right-click menu has Actual Size, Fit Width, Copy Image, Show in Finder and Delete Image. The width is stored as `![alt](path "width=480")`, which stays valid Markdown.
- **Images, dividers, diagrams and boards are single objects**: the caret steps over them, typing next to one starts a new line, and Backspace after one selects it (a second Backspace deletes it).
- **Comments** (⇧⌘M or `/comment`): `<!-- … -->` shows as a tinted private note (pick its colour in Settings ▸ Typography) and is left out of counts and exports. Return in a one-line comment starts a normal line below it, and Return or Backspace in an empty comment removes it. ⇧⌘M on a comment takes the marks off.

</details>

<details>
<summary><b>Outline, folding, zoom and moving blocks</b></summary>

- **Outline card** (⌥⌘O, also in View ▸ Show Outline, so it works while the toolbar is hidden): a floating glass card with the page's headings. Click one to jump to it. Its “Linked from” section lists the pages that link to this one. On narrow windows the text moves aside so the card never covers it.
- **Heading rail**: the page's headings as short dashes along the right edge, with the sections on screen darker. Hovering magnifies the dashes around the pointer and names the heading under it. Click a dash to go to its heading, drag along the rail to run through the page, or ⌥-click to zoom into that section.
- **Folding**: headings and list items with children fold from a chevron in the margin or with ⌥⌘← / ⌥⌘→ (⌥⇧⌘← / ⌥⇧⌘→ fold or unfold everything). A folded line keeps a “⋯ 12 lines” capsule that unfolds on click. Find, and anything else that takes you to hidden text, unfolds what hides it.
- **Zoom**: ⌥⌘↩, ⌥-click on the heading rail, or the outline card's zoom button shows one section alone under glass breadcrumbs. Clicking a bullet zooms into that list item, and its crumbs lead back through the items and headings around it. Esc steps out one level at a time, and Outline ▸ Show Whole Page leaves the zoom.
- **Moving blocks**: ⌥⌘↑ / ⌥⌘↓ move the section, list item (with its children) or block at the caret past its neighbour, as one undo step.
- Folds and zoom are view state kept per page while Type is open. They're never written to the file, and saving, undo, Find, export and word counts still see the hidden text. Typing and deleting never change text that a fold or zoom hides.

</details>

<details>
<summary><b>Boards</b></summary>

- A board is a plain nested Markdown list with a `<!-- board -->` line directly above it. Top-level items are columns, their children are cards, and anything deeper is a card's details. `/board` inserts one to start from.
- Cards are edited in place, dragged between columns with a lift and a parting gap, checked, folded and added from hover controls. ⌥⌘↑ / ⌥⌘↓ move a card within its column, and ⌥⌘← / ⌥⌘→ move it to the top of the column beside it.
- Every change goes through the page as one undoable edit that touches only the lines it must, so indentation, list markers, checkboxes and inline Markdown survive untouched. Drawing the board never changes the text.
- Boards remember collapsed columns and folded card details while Type is open; nothing about them is stored in the file.
- HTML and PDF exports show the columns side by side; other formats export the list.

</details>

<details>
<summary><b>Diagrams</b></summary>

- Write or paste a ` ```mermaid ` code block and it becomes a diagram on the page, drawn by a bundled copy of [Mermaid](https://mermaid.js.org) in the page's font and theme colours, with soft curved edges and rounded boxes.
- The Diagram slash command opens an editor with the code beside a live preview and flowchart, sequence, mind map and timeline examples to start from. Done (⌘↩) writes the fence on its own lines; editing an existing diagram replaces only the fence's body, as one undo step.
- The right-click menu has Edit Diagram…, Copy Image, Show Code (shows the code block in place of the drawing until the caret leaves it) and Delete.
- The Markdown never changes: the code sits hidden behind the drawing, and the caret steps over it.
- Exports draw diagrams too: inline SVG in web pages (light and dark) and PDF, and a sharp picture in Word and RTF.

</details>

<details>
<summary><b>Notebooks, pages and the library</b></summary>

- **Sidebar**: a notebook switcher at the top (click the notebook's name to show or hide the list of notebooks) and the current notebook's pages below it. Hide it with the toolbar's sidebar button or ⌃⌘S. Open more library windows with ⌥⌘N or as native tabs.
- A notebook is a folder and a page is a Markdown file in your library folder (default `~/Documents/Type`, changeable in Settings ▸ General). Pages save automatically. If another app changes the file while you have unsaved edits, your version is kept and the other one is saved beside it as `<name> (conflict <date>).md`.
- A page is named after its first heading, like OneNote, and its file is renamed to match when you leave the page. Pages keep their place in the list while you work in a notebook, and are re-sorted (by date modified or name) when you come back to it.
- Create a page with ⌘N or the New Page button at the bottom of the sidebar, and a notebook with ⇧⌘N (it's created once you name it; Esc cancels). Double-click to rename in place (renaming a page rewrites its heading); ↑/↓ move between pages.
- Drag a page onto a notebook in the switcher to move it (its images come along), or drag notebooks to reorder them (the order is kept in preferences, not in your library).
- Duplicate, Show in Finder and Move to Trash are in the context menu, and moving to the Trash from there asks first. ⌘⌫ in the page list moves the page to the Trash at once, and Edit ▸ Undo puts it back where it was.

</details>

<details>
<summary><b>Search, links and navigation</b></summary>

- **Search all pages** (⌥⌘F, the sidebar's search field): every notebook, titles and text. A "quoted phrase" stays together, and case and accents never matter. Results are grouped by notebook with a line around the match. Opening one goes to the match, tints every match on the page and marks them along the scroll bar.
- **Find** (⌘F) and **Find and Replace** (⌥⇧⌘F) work within the page.
- **Open Quickly** (⇧⌘O): a glass panel that finds any page by fuzzy match, or a page's headings with `page#heading`. ↑/↓ move, Return opens, ⌘Return opens in a new window, Esc closes.
- **Back and Forward** (⌘[ / ⌘], in the Go menu): each window remembers where you've been and returns to the page, caret and scroll you left. The page slides in the direction of travel.
- **Page links**: `[[Page]]`, `[[Page#Heading]]`, `[[#Heading]]`, `[[Page|shown text]]` and `[[Notebook/Page]]`. Typing `[[` suggests pages, and resting on a link previews it. ⌘-click follows a link in this window and ⌥⌘-click opens it in a new one. ⌘-click on a link to a page that doesn't exist yet offers to create it.
- When a linked page is renamed, a prompt offers to update the links to it. Nothing in another page changes until you click Update.
- Edit ▸ Copy Link to Heading copies a `[[Page#Heading]]` link to the section the caret is in.
- Spell-check and autocorrect stay out of page links. Exports show links as their text.

</details>

<details>
<summary><b>Themes, fonts and typography</b></summary>

- **Themes**: Plain, Paper, Sepia, Slate, Ink, Graphite, Glacier and Rosewood, each designed separately for Light and Dark. A theme sets the page, ink, secondary text, links, checkboxes, quote bars, highlights, code, table grid, dividers, image outlines and selection, and tints the sidebar and status pill glass. Plain keeps the macOS colours and your accent colour on a white or black page. Pick one in Settings ▸ General (shown as small Light/Dark pages) or View ▸ Theme; windows crossfade when it changes. Appearance follows the system or stays Light or Dark.
- **Fonts panel** (Aa in the toolbar): Body, Headings and Code tabs, search, and filters for All, My Fonts, starred fonts and each kind (Serif, Sans, Mono, Display, Script). Names are set in their own fonts, and all-caps or very condensed faces get a DISPLAY tag. ↑/↓ try fonts with the page changing live; Return keeps, Esc undoes. ⌃⌥← / ⌃⌥→ (View ▸ Previous Font / Next Font) cycle your starred fonts.
- **Font catalogue**: choose or rescan a folder of font families in Settings ▸ Typography. Type reads it in the background, sorts the families by kind and registers them for its own process only, so nothing is installed and the folder is never changed. A missing font falls back to the system font. PDF, print and HTML exports embed catalogue fonts; Word documents name them.
- **Built-in faces**: New York, SF Pro, SF Pro Rounded and SF Mono, plus any installed font.
- **Typography**: body weight (Light, Regular, Medium), size, line height, paragraph spacing, text width (Narrow, Medium, Wide, Full Width), writing direction (including right-to-left), caret colour, hidden caret, and selection colour (the theme's, preset tints or any custom colour, in Settings ▸ Typography ▸ Selection).
- **Zoom** (⌘= ⌘- ⌘0, or the Size slider in the Fonts panel) changes only how big the page looks, never the Markdown.

</details>

<details>
<summary><b>Focus, sound and statistics</b></summary>

- **Focus mode** (⇧⌘F): dims everything except the current paragraph, with adjustable opacity in Settings ▸ Writing.
- **Typewriter scrolling** (⌃⌘T): keeps the caret line vertically centred.
- **Typing sounds** (⌥⌘S): six synthesized profiles (Mechanical, Typewriter with a return bell, Soft Keys, Thock, Clicky, Bubble), each with distinct key, space, return and delete sounds. Pick and preview them in Settings ▸ Sound, in View ▸ Typing Sound, or by holding the toolbar's speaker button.
- **Statistics** (⌃⌘W to show or hide): a glass pill with word, character and reading-time counts, and a popover with full stats. Settings ▸ Statistics sets whether characters include spaces and your reading speed.
- **Writing goals**: a progress ring and a celebration when you reach the goal (saved per page).
- **Toolbar**: fonts, focus, typewriter, typing sounds, export and the outline. It hides while you type and comes back when you move the mouse (View ▸ Hide Toolbar While Typing). Text scrolled under it fades out in the page's own colour.
- **Hairline scroll bar**: a thin bar with no track that shows while the page moves, fades a moment after, and widens when the pointer comes near.

</details>

<details>
<summary><b>Import, export and standalone documents</b></summary>

- **Standalone documents**: Markdown and text files opened from Finder (or File ▸ New Standalone Document, ⌃⌘N) use the native macOS document model, so you get Open Recent, autosave, **Versions** (File ▸ Revert To ▸ Browse All Versions), Duplicate, Rename and crash recovery.
- **Open**: Markdown, plain text, RTF and Word (.docx). Rich text is converted to Markdown, keeping headings, bold, italic, strikethrough, links and lists.
- **Export** (File ▸ Export or the toolbar): PDF, HTML, Word, RTF, Markdown and plain text. PDF and printing (⌘P) are laid out by WebKit with a print stylesheet (0.75 in margins; quotes, code blocks, tables and checklists keep their styling). Web pages inline their images so they stand alone.

</details>

## How it works

Type is a SwiftUI app with an AppKit editor at its centre.

- **The editor** (`TypeTextView`) is a TextKit 1 `NSTextView` subclass. The text storage always holds the page's exact Markdown; what you see is drawn from it.
- **The Markdown styler** (`MarkdownStyler`) reads the Markdown and sets fonts, colours, paragraph styles and table geometry on it. It restyles only the paragraphs an edit touches, and finds blocks that span several paragraphs, like code fences and tables, with a page-wide scan.
- **Hidden syntax**: Markdown markers are marked hidden and turned into zero-width glyphs in the layout manager's glyph generation, and some characters get a substitute glyph (a list's `-` is drawn as •). The caret, selection, copy and delete all work around the hidden ranges. `MarkdownEscapes` handles the backslash escapes that keep typed characters literal.
- **Collapsed lines**: text can stay in the page but take no room on screen. Folds, zoom, and the source lines of blocks drawn by their own views (boards and diagrams) use this. Saving, undo, Find, export and word counts still see the text, and edits can't reach into it.
- **Block views**: images, diagrams and boards are views laid over the text where their source lines are. `BlockMap` reads sections, list items and blocks from the text, so folding, zooming and moving blocks agree on where things start and end. `BlockMover` turns a move into a single edit.
- **Inline formatting** (`InlineFormatter`) toggles bold, italic and the rest on one line of Markdown at a time, merging and splitting runs so the markers stay balanced.
- **The caret** is drawn by `CaretOverlay`, a font-height bar that glides between positions and leaves fading “ghosts” of deleted characters.
- **Diagrams** are rendered by a bundled Mermaid in an off-screen `WKWebView` with a non-persistent data store and a content rule that blocks every web address. The SVG is styled with the page's font and theme.
- **The library** (`LibraryStore`) lists notebook folders and their pages, caches headings by modification date, and watches the folder with FSEvents (`DirectoryWatcher`). Each open page is a `PageModel` that saves shortly after you stop typing and keeps outside edits as conflict copies.
- **Export** renders Markdown to HTML with a compact renderer (`MarkdownHTML`), then hands it to WebKit for PDF and printing or to AppKit for Word and RTF. Diagram pictures are put back into Word and RTF files after AppKit writes them.
- **Typing sounds** are synthesized at launch, so the app ships no audio files.

### Project layout

```
Type/
  App/        App entry, settings store, themes, font catalogue, menu commands (Type, Go, Outline), debug snapshot hook
  Diagrams/   Mermaid renderer (offline web view), diagram style and theme colours, starter examples
  Document/   FileDocument for standalone files, RTF/DOCX → Markdown importer
  Editor/     TypeTextView (TextKit 1), Markdown styler, hidden-syntax glyphs, collapsed lines, outlining,
              block map and mover, image and diagram blocks, caret overlay, controller, sounds, stats
    Board/    Board model, view, drag and keyboard controller, card text field
  Export/     Markdown → HTML renderer, exporter (PDF/HTML/DOCX/RTF/MD/TXT/print), diagrams and boards in exports
  Library/    Library store, page model (autosave), folder watcher, search, page links, history, Open Quickly, window
  Resources/  Bundled Mermaid and its licence
  UI/         Editor pane and toolbar, format bar, fonts panel, outline card, rails, breadcrumbs, glass components, settings
TypeTests/    Writing, formatting, hidden syntax, lists, tables, images, themes, fonts, outlining, boards, diagrams,
              navigation, library, export round-trips and visual renders
scripts/      make-icon.swift renders the app icon
```

## Contributing

Issues and pull requests are welcome. A few things to know:

- Run `xcodegen generate` after adding or removing files, and keep `project.yml` as the source of truth for the project.
- Run the tests before opening a pull request. They run in a temporary library, so they're safe on a Mac with real notes.
- Type's rule is that a page's file belongs to the writer. Showing a page must never rewrite it, view state (folds, zoom, board layout) stays out of the file, and every edit should be one clean undo step.
- Commit messages follow the `feat:`, `fix:`, `test:` and `docs:` style in the history.

## Privacy

Type has no accounts, analytics, telemetry or update checks, and there's no networking code in the app. Your pages stay in the folder you chose, and your preferences stay on your Mac. Diagrams are drawn by a bundled copy of Mermaid in an offline web view that blocks every web address. Type reaches the web only when you ask it to: ⌘-clicking a web link opens it in your browser, and printing or exporting a page whose Markdown points at an image on the web lets the system's HTML engine load that image.

## License

Type is released under the [MIT License](LICENSE). You're free to use, change and share it, including in your own projects, as long as the copyright notice and license text come along.

Type bundles [Mermaid](https://github.com/mermaid-js/mermaid), which is MIT licensed; its license is in [`Type/Resources/Mermaid/mermaid-LICENSE.txt`](Type/Resources/Mermaid/mermaid-LICENSE.txt).

## Acknowledgements

Type's original feature set was modeled on Calmly Writer.
