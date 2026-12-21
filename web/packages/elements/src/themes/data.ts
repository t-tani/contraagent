// The built-in themes: one value for every colour token, per theme, and the
// rules that apply them. Plain data and plain functions (no Lit, no DOM at
// import), so a page, a build script and the documentation site can read them
// too (`@contraagent/elements/themes`).
//
// A theme is a value for each `--ca-*` property (TOKENS, tokens-list.ts) that
// has no `derive`: `data-ca-theme="<name>"` on an element sets them there (the
// rules below), so that element, everything inside it (the page's own CSS too)
// and every element's shadow root read the same properties. A `--ca-*` property
// set on that element or inside it wins over the theme. With neither, an element
// shows contraagent Light or contraagent Dark, as the page's `color-scheme` says
// (the fallbacks in `tokenStyles`, styles/tokens.ts).
import { TOKENS } from './tokens-list.js';

/**
 * The built-in themes, in the order of the monitor's theme control. Each is a
 * full set of tokens. Sources (all MIT-licensed):
 * - `contraagent-dark`, `contraagent-light`: this package's own palette, MIT.
 * - `github-dark`, `github-light`, `high-contrast`: GitHub Primer primitives
 *   (dark, light and dark high contrast), https://github.com/primer/primitives, MIT, (c) GitHub Inc.
 * - `one-dark`: Atom One Dark, https://github.com/atom/atom/tree/master/packages/one-dark-syntax, MIT, (c) GitHub Inc.
 * - `nord`: Nord, https://www.nordtheme.com, MIT, (c) Arctic Ice Studio and Sven Greb.
 */
export const THEME_NAMES = [
  'contraagent-dark',
  'contraagent-light',
  'github-dark',
  'github-light',
  'one-dark',
  'nord',
  'high-contrast',
] as const;
export type ThemeName = (typeof THEME_NAMES)[number];
/** A reader's choice: a theme, or `system` (contraagent Dark or contraagent Light, as the system's colour scheme). */
export type ThemeChoice = ThemeName | 'system';
/** The choices in the monitor's control, in order. */
export const THEME_CHOICES: readonly ThemeChoice[] = [
  'system',
  'contraagent-dark',
  'contraagent-light',
  'github-dark',
  'github-light',
  'one-dark',
  'nord',
  'high-contrast',
];
/** The themes after the first divider of the control: palettes of code editors. */
export const EDITOR_THEMES: readonly ThemeName[] = ['github-dark', 'github-light', 'one-dark', 'nord', 'high-contrast'];
/** The choice of a reader who has not chosen: the system's colour scheme. */
export const DEFAULT_CHOICE: ThemeChoice = 'system';
/** What `system` shows, by the system's colour scheme. */
export const SYSTEM_THEMES = { dark: 'contraagent-dark', light: 'contraagent-light' } as const satisfies Record<string, ThemeName>;

/** The name of every token a theme sets (every token without `derive`). */
export type ThemeToken =
  | 'backdrop'
  | 'bg'
  | 'card'
  | 'panel'
  | 'panel2'
  | 'raise'
  | 'well'
  | 'track'
  | 'line'
  | 'line2'
  | 'shadow'
  | 'text'
  | 'text-2'
  | 'text-muted'
  | 'accent'
  | 'focus'
  | 'focus-width'
  | 'selection'
  | 'status-failed'
  | 'status-attention'
  | 'status-done'
  | 'status-running'
  | 'status-muted'
  | 'tint'
  | 'agent'
  | 'meter'
  | 'tok-input'
  | 'tok-cache-read'
  | 'tok-cache-write'
  | 'tok-output'
  | 'series-1'
  | 'series-2'
  | 'series-3'
  | 'series-4'
  | 'series-5'
  | 'series-6'
  | 'code-keyword'
  | 'code-string'
  | 'code-number'
  | 'code-constant'
  | 'code-comment'
  | 'code-function'
  | 'code-type'
  | 'code-name';

export interface Theme {
  /** The name the theme control shows; a theme's own name, the same in every language. */
  label: string;
  /** Light or dark: the `color-scheme` (native controls, scrollbars) and what `system` picks by. */
  scheme: 'dark' | 'light';
  tokens: Record<ThemeToken, string>;
}

// The two contraagent themes: the surfaces and the text are one warm neutral (a
// little yellow, almost no chroma: carbon in the dark theme, paper in the light
// one) in even steps of lightness, so a colour on them is a status, the accent (a
// vermilion, apart from every status) or an identity and nothing else.
// Where a value differs from its source palette, the comment says so and why
// (the contrast rules: text 4.5:1 on every surface and tint, 7:1 in high contrast).
// The series colours are one categorical palette in a fixed order (blue, orange,
// aqua, yellow, magenta, green), its light steps in a light theme and its dark
// steps in a dark one. In that order every adjacent pair stays apart for the
// colour-blind (CVD ΔE ≥ 8.4) and for everyone (ΔE ≥ 19) on each theme's card;
// some sit under 3:1 against a card, so an element that uses them names each
// series in words too (a legend, a table). They are never a status.
export const THEMES: Record<ThemeName, Theme> = {
  'contraagent-dark': {
    label: 'contraagent Dark',
    scheme: 'dark',
    tokens: {
      backdrop: '#080807',
      bg: '#0c0c0b',
      card: '#111110',
      panel: '#111110',
      panel2: '#161614',
      raise: '#1f1f1c',
      well: '#070706',
      track: '#242420',
      line: '#262521',
      line2: '#3f3e38',
      shadow: '#000000',
      text: '#f2f1ec',
      'text-2': '#c8c6be',
      'text-muted': '#9c998f',
      accent: '#ff884d',
      focus: '#ff884d',
      'focus-width': '2px',
      selection: '#ff884d40',
      'status-failed': '#ff6b81',
      'status-attention': '#e8ba30',
      'status-done': '#3ecf8e',
      'status-running': '#4cc9f0',
      'status-muted': '#9c998f',
      tint: '12%',
      agent: '#7ab8cc',
      meter: '#8a877d',
      'tok-input': '#7ab8cc',
      'tok-cache-read': '#3f3e38',
      'tok-cache-write': '#8a877d',
      'tok-output': '#ff884d',
      'series-1': '#3987e5',
      'series-2': '#d95926',
      'series-3': '#199e70',
      'series-4': '#c98500',
      'series-5': '#d55181',
      'series-6': '#008300',
      'code-keyword': '#ff9b6a',
      'code-string': '#7fd9a8',
      'code-number': '#ebd078',
      'code-constant': '#ff9b6a',
      'code-comment': '#969389',
      'code-function': '#82cfff',
      'code-type': '#ebd078',
      'code-name': '#c8c6be',
    },
  },
  // The same hues as contraagent Dark (accent, statuses, identity, code), with
  // the lightness and saturation set for a light page.
  'contraagent-light': {
    label: 'contraagent Light',
    scheme: 'light',
    tokens: {
      backdrop: '#eae7df',
      bg: '#f2f0ea',
      card: '#faf9f5',
      panel: '#faf9f5',
      panel2: '#efede6',
      raise: '#e4e1d8',
      well: '#e9e6de',
      track: '#d8d4c9',
      line: '#cfcabc',
      line2: '#9e998c',
      shadow: '#1414122e',
      text: '#141412',
      'text-2': '#383733',
      'text-muted': '#57554f',
      accent: '#a83800',
      focus: '#a83800',
      'focus-width': '2px',
      selection: '#a8380026',
      'status-failed': '#b41638',
      'status-attention': '#6e4b00',
      'status-done': '#096644',
      'status-running': '#0b5d75',
      'status-muted': '#57554f',
      tint: '10%',
      agent: '#165668',
      meter: '#858075',
      'tok-input': '#165668',
      'tok-cache-read': '#cfcabc',
      'tok-cache-write': '#7a766c',
      'tok-output': '#a83800',
      'series-1': '#2a78d6',
      'series-2': '#eb6834',
      'series-3': '#1baf7a',
      'series-4': '#eda100',
      'series-5': '#e87ba4',
      'series-6': '#008300',
      'code-keyword': '#9e3400',
      'code-string': '#0b6340',
      'code-number': '#6e4b00',
      'code-constant': '#9e3400',
      'code-comment': '#57554f',
      'code-function': '#0c5670',
      'code-type': '#6e4b00',
      'code-name': '#2b2a27',
    },
  },
  'github-dark': {
    label: 'GitHub Dark',
    scheme: 'dark',
    tokens: {
      backdrop: '#010409',
      bg: '#010409',
      card: '#0d1117',
      panel: '#0d1117',
      panel2: '#151b23',
      raise: '#212830',
      well: '#010409',
      track: '#262c36',
      line: '#262c36',
      line2: '#3d444d',
      shadow: '#010409',
      text: '#f0f6fc',
      'text-2': '#d1d7e0',
      'text-muted': '#9299a2',
      accent: '#4796fb',
      focus: '#1f6feb',
      'focus-width': '2px',
      selection: '#388bfd4d',
      'status-failed': '#fc554d',
      'status-attention': '#d29922',
      'status-done': '#3fb950',
      'status-running': '#39c5cf',
      'status-muted': '#9198a1',
      tint: '15%',
      agent: '#ab7df8',
      meter: '#656c76',
      'tok-input': '#58a6ff',
      'tok-cache-read': '#2f3742',
      'tok-cache-write': '#656c76',
      'tok-output': '#d2a8ff',
      'series-1': '#3987e5',
      'series-2': '#d95926',
      'series-3': '#199e70',
      'series-4': '#c98500',
      'series-5': '#d55181',
      'series-6': '#008300',
      'code-keyword': '#ff7b72',
      'code-string': '#a5d6ff',
      'code-number': '#79c0ff',
      'code-constant': '#79c0ff',
      'code-comment': '#9198a1',
      'code-function': '#d2a8ff',
      'code-type': '#ffa657',
      'code-name': '#7ee787',
    },
  },
  'github-light': {
    label: 'GitHub Light',
    scheme: 'light',
    tokens: {
      backdrop: '#f6f8fa',
      bg: '#f6f8fa',
      card: '#ffffff',
      panel: '#ffffff',
      panel2: '#ffffff',
      raise: '#eff2f5',
      well: '#f6f8fa',
      track: '#e6eaef',
      line: '#d1d9e0',
      line2: '#b7c0ca',
      shadow: '#1f232833',
      text: '#1f2328',
      'text-2': '#393f46',
      'text-muted': '#59636e',
      accent: '#0165d6',
      focus: '#0165d6',
      'focus-width': '2px',
      selection: '#0969da33',
      'status-failed': '#cd1e2b',
      'status-attention': '#916103',
      'status-done': '#147b33',
      'status-running': '#10767d',
      'status-muted': '#59636e',
      tint: '8%',
      agent: '#804ddc',
      meter: '#818b98',
      'tok-input': '#54aeff',
      'tok-cache-read': '#d1d9e0',
      'tok-cache-write': '#818b98',
      'tok-output': '#a475f9',
      'series-1': '#2a78d6',
      'series-2': '#eb6834',
      'series-3': '#1baf7a',
      'series-4': '#eda100',
      'series-5': '#e87ba4',
      'series-6': '#008300',
      'code-keyword': '#cf222e',
      'code-string': '#0a3069',
      'code-number': '#0550ae',
      'code-constant': '#0550ae',
      'code-comment': '#59636e',
      'code-function': '#6639ba',
      'code-type': '#953800',
      'code-name': '#116329',
    },
  },
  'one-dark': {
    label: 'One Dark',
    scheme: 'dark',
    tokens: {
      backdrop: '#21252b',
      bg: '#21252b',
      card: '#282c34',
      panel: '#282c34',
      panel2: '#2c313a',
      raise: '#2c313a',
      well: '#21252b',
      track: '#3a3f4b',
      line: '#181a1f',
      line2: '#4b5263',
      shadow: '#0e1013',
      text: '#d7dae0',
      'text-2': '#abb2bf',
      'text-muted': '#a7afbe',
      accent: '#64b2f2',
      focus: '#528bff',
      'focus-width': '2px',
      selection: '#3e4451',
      'status-failed': '#fc858d',
      'status-attention': '#e5c07b',
      'status-done': '#98c379',
      'status-running': '#57b7c3',
      'status-muted': '#a7afbe',
      tint: '12%',
      agent: '#d788ee',
      meter: '#5c6370',
      'tok-input': '#61afef',
      'tok-cache-read': '#3e4451',
      'tok-cache-write': '#5c6370',
      'tok-output': '#c678dd',
      'series-1': '#3987e5',
      'series-2': '#d95926',
      'series-3': '#199e70',
      'series-4': '#c98500',
      'series-5': '#d55181',
      'series-6': '#008300',
      'code-keyword': '#c678dd',
      'code-string': '#98c379',
      'code-number': '#d19a66',
      'code-constant': '#d19a66',
      'code-comment': '#8f949e',
      'code-function': '#61afef',
      'code-type': '#e5c07b',
      'code-name': '#e57780',
    },
  },
  nord: {
    label: 'Nord',
    scheme: 'dark',
    tokens: {
      backdrop: '#2e3440',
      bg: '#242933',
      card: '#2e3440',
      panel: '#2e3440',
      panel2: '#323946',
      raise: '#3b4252',
      well: '#272c36',
      track: '#3b4252',
      line: '#3b4252',
      line2: '#4c566a',
      shadow: '#1d2129',
      text: '#eceff4',
      'text-2': '#d8dee9',
      'text-muted': '#adbcd9',
      accent: '#9dbedf',
      focus: '#88c0d0',
      'focus-width': '2px',
      selection: '#4c566a',
      'status-failed': '#fe9aa1',
      'status-attention': '#ebcb8b',
      'status-done': '#a5c18e',
      'status-running': '#89c1d1',
      'status-muted': '#adbcd9',
      tint: '13%',
      agent: '#d0a9c9',
      meter: '#7b88a1',
      'tok-input': '#5e81ac',
      'tok-cache-read': '#4c566a',
      'tok-cache-write': '#7b88a1',
      'tok-output': '#b48ead',
      'series-1': '#3987e5',
      'series-2': '#d95926',
      'series-3': '#199e70',
      'series-4': '#c98500',
      'series-5': '#d55181',
      'series-6': '#008300',
      'code-keyword': '#81a1c1',
      'code-string': '#a3be8c',
      'code-number': '#b993b2',
      'code-constant': '#d58e78',
      'code-comment': '#8f9db8',
      'code-function': '#88c0d0',
      'code-type': '#8fbcbb',
      'code-name': '#8fbcbb',
    },
  },
  'high-contrast': {
    label: 'High contrast',
    scheme: 'dark',
    tokens: {
      backdrop: '#010409',
      bg: '#010409',
      card: '#0a0c10',
      panel: '#0a0c10',
      panel2: '#0a0c10',
      raise: '#1c2128',
      well: '#010409',
      track: '#272b33',
      line: '#7a828e',
      line2: '#9ea7b3',
      shadow: '#000000',
      text: '#ffffff',
      'text-2': '#f0f3f6',
      'text-muted': '#bdc4cc',
      accent: '#7abbfe',
      focus: '#7abbfe',
      'focus-width': '3px',
      selection: '#409eff66',
      'status-failed': '#ffacb8',
      'status-attention': '#fad209',
      'status-done': '#0ef38e',
      'status-running': '#62ceff',
      'status-muted': '#bdc4cc',
      tint: '12%',
      agent: '#c299fe',
      meter: '#9ea7b3',
      'tok-input': '#409eff',
      'tok-cache-read': '#525964',
      'tok-cache-write': '#9ea7b3',
      'tok-output': '#dbb7ff',
      'series-1': '#3987e5',
      'series-2': '#d95926',
      'series-3': '#199e70',
      'series-4': '#c98500',
      'series-5': '#d55181',
      'series-6': '#008300',
      'code-keyword': '#ff9492',
      'code-string': '#addcff',
      'code-number': '#91cbff',
      'code-constant': '#91cbff',
      'code-comment': '#bdc4cc',
      'code-function': '#dbb7ff',
      'code-type': '#ffb757',
      'code-name': '#72f088',
    },
  },
};

const propOf: Readonly<Record<string, string>> = Object.fromEntries(TOKENS.map((t) => [t.name, t.prop]));

/** A theme's selector on a page: `:where()` gives it no specificity, so any rule of the page that sets a `--ca-*` property wins. */
export const pageThemeSelector = (name: ThemeName): string => `:where([data-ca-theme="${name}"])`;

/**
 * The rules that apply each theme: each sets `color-scheme`, `--ca-color-scheme`
 * and the theme's `--ca-*` properties. The selector per theme name is
 * `pageThemeSelector` unless given; inside a shadow root, `n => `:host([data-ca-theme="${n}"])``.
 */
export function themeRules(selector: (name: ThemeName) => string = pageThemeSelector): string {
  return THEME_NAMES.map((n) => {
    const t = THEMES[n];
    const decls = Object.entries(t.tokens).map(([k, v]) => `${propOf[k]}: ${v};`);
    return `${selector(n)} { color-scheme: ${t.scheme}; --ca-color-scheme: ${t.scheme}; ${decls.join(' ')} }`;
  }).join('\n');
}
