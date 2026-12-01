// Content and design data for the Type product site.
// Theme colors are copied from Type/App/Themes.swift (ThemePalette.designs) so the site wears the app's own palettes.
// Plain follows macOS system colors in the app; here it uses the default system values.

export type Mode = 'light' | 'dark';
export interface Swatch { page: string; sidebar: string; ink: string; muted: string; accent: string; selection: string; highlight: string; code: string; rule: string }
export interface Theme { id: string; label: string; line: string; light: Swatch; dark: Swatch }

const sw = (hex: string): Swatch => {
  const [page, sidebar, ink, muted, accent, selection, highlight, code, rule] = hex.split(' ');
  return { page, sidebar, ink, muted, accent, selection, highlight, code, rule };
};

export const themes: Theme[] = [
  { id: 'plain', label: 'Plain', line: 'Your Mac’s own colors, and nothing else.',
    light: sw('#FFFFFF #F5F5F7 #1D1D1F #6E6E73 #0A7AFF #CCE0FF #FFF2A8 #F2F2F4 #E3E3E6'),
    dark: sw('#000000 #161617 #F5F5F7 #98989D #0A84FF #1E3A5F #5C5226 #161618 #2C2C2E') },
  { id: 'paper', label: 'Paper', line: 'A fresh page, with a little warmth in it.',
    light: sw('#FAF8F3 #F1EEE7 #23201B #6C655A #33507F #DCE3EE #F6E3A1 #F0EDE5 #E3DED4'),
    dark: sw('#1C1B19 #252320 #E7E2D8 #9A9387 #9DB4DB #34404F #4E4428 #24221F #34312C') },
  { id: 'sepia', label: 'Sepia', line: 'Old-library light for the long stories.',
    light: sw('#F5ECDC #EDE2CF #3A2C1E #76614A #82522A #E6D3B3 #EFD38A #EDE1CB #DDCCB0'),
    dark: sw('#221B14 #2B231B #EADBC4 #A8937A #E0A96D #4A3A28 #533E1D #2A2219 #3A2F24') },
  { id: 'slate', label: 'Slate', line: 'Cool blue-grey, for clear thinking.',
    light: sw('#EEF2F6 #E4E9F0 #1C2531 #586779 #3459A3 #CCD8EC #F3DC8B #E2E8F0 #D3DBE6'),
    dark: sw('#151A21 #1D232C #D6DEE8 #8795A8 #8EB1EE #2A3A54 #483F23 #1C222B #2A323D') },
  { id: 'ink', label: 'Ink', line: 'Midnight navy, with a touch of gold.',
    light: sw('#F6F4EE #ECE8DE #172033 #5E6577 #84631F #E4DCC6 #EBD9A0 #ECE8DD #DCD5C4'),
    dark: sw('#070B14 #0C1220 #E8E2D2 #8F95A3 #D4B26A #222B40 #4D4024 #0D1322 #1A2132') },
  { id: 'graphite', label: 'Graphite', line: 'Pure neutral. Nothing but the words.',
    light: sw('#F4F4F2 #EAEAE7 #1F1F1F #646462 #4A4A48 #D6D6D3 #E6E1C8 #EBEBE8 #DADAD6'),
    dark: sw('#191919 #222221 #E3E3E0 #92928F #C8C8C4 #3A3A38 #474232 #202020 #2E2E2D') },
  { id: 'glacier', label: 'Glacier', line: 'Clear mountain air, with teal for the details.',
    light: sw('#F1F6F7 #E6EEF0 #15282D #546970 #1F6F78 #CBE3E6 #F0DE95 #E5EEF0 #D2E0E3'),
    dark: sw('#0E171A #142024 #D3E6E8 #7F9A9F #6CC6CB #1F3A40 #45432A #132024 #20313A') },
  { id: 'rosewood', label: 'Rosewood', line: 'Warm and soft, with a rose for the links.',
    light: sw('#F8F1EF #F0E5E2 #33222A #7A6068 #9B3D5A #EBD3D9 #F2DA9B #F0E6E4 #E3D2D0'),
    dark: sw('#1B1416 #241B1E #EBDCDF #A68C93 #E58FA8 #4A2E38 #4E3E2A #221A1D #33262B') },
];

export const site = {
  name: 'Type',
  title: 'Type · Room to write. A calm Markdown writing app for Mac.',
  description: 'Type is a calm, native Markdown writing app for macOS: eight themes, boards, diagrams, outlining and a page that gets out of your way, all in plain files you own. Free and open source.',
  github: 'https://github.com/ahsanjahangirmir/type',
  compatibility: 'macOS 26 or later',
};

export const keycaps = ['T', 'y', 'p', 'e', '#', '*', '⌘', '⌥', '↩', '⇧', '/', '[', ']', '“', '”', '—', '¶', '→', 'a', 'W', '⌫', '=', '>', '?'];

export const boardList = [
  { column: 'Ideas', cards: ['A letter to my younger self', 'Interview the bookbinder', 'Photo essay: the harbor'] },
  { column: 'Writing', cards: ['The lantern essay', 'Notes on slowness'] },
  { column: 'Editing', cards: ['Introduction', 'On walking'] },
  { column: 'Done', cards: ['Cover sketch', 'Table of contents'] },
];

export const pages = [
  { title: 'A little room to think', notebook: 'Field Notes' },
  { title: 'Reading list', notebook: 'Field Notes' },
  { title: 'Words I like', notebook: 'Field Notes' },
  { title: 'On walking', notebook: 'Field Notes' },
  { title: 'Tuesday, first light', notebook: 'Journal' },
  { title: 'A rainy Sunday', notebook: 'Journal' },
  { title: 'Notes from the train', notebook: 'Journal' },
  { title: 'The keeper', notebook: 'The Lighthouse' },
  { title: 'Characters', notebook: 'The Lighthouse' },
  { title: 'Story map', notebook: 'The Lighthouse' },
  { title: 'Spring launch', notebook: 'Studio' },
  { title: 'From idea to essay', notebook: 'Studio' },
  { title: 'A writing year', notebook: 'Studio' },
];

export const smallThings = [
  { title: 'Tables', text: 'A real grid. Tab between cells; Return adds a row.', key: 'Tab' },
  { title: 'Checklists', text: 'Boxes you can click, that cross their line out.', key: '⇧⌘9' },
  { title: 'Comments', text: 'Private notes, tinted, and left out of exports.', key: '⇧⌘M' },
  { title: 'Highlights', text: 'Mark the line you’ll come back to.', key: '⇧⌘H' },
  { title: 'Word count & goals', text: 'Words, characters, reading time and a goal ring.', key: '⌃⌘W' },
  { title: 'Images', text: 'Paste or drop them in, then resize from the corner.', key: '⌘V' },
  { title: 'Smart typing', text: 'Curly quotes, em dashes and arrows as you type.', key: '--  →  —' },
  { title: 'Versions', text: 'Standalone files get autosave and macOS Versions.', key: '⌃⌘N' },
];
