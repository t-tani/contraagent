// A Vite plugin for the built bundles (the monitor's `app.js`, ui's `./bundle`): in the text of
// each Lit `html` and `svg` template of the packages' sources, the indentation after a line break
// goes. The minifier leaves template text alone, so this is what keeps the indentation out.
//
// Where whitespace is shown as written, nothing changes: inside <pre>, <textarea>, <code>,
// <script> and <style>, in a template written inside one of them, and in an attribute's quoted
// value. Elsewhere a line break and the spaces around it render as one space (white-space normal
// or nowrap) or as one line break (pre-line), so a run of whitespace with a line break in it
// becomes one line break in text and one space between a tag's attributes.
import ts from 'typescript';

/** The elements whose text keeps its whitespace. */
const KEEP = new Set(['pre', 'textarea', 'code', 'script', 'style']);

/** What a run of whitespace with a line break becomes where the browser collapses it: in text, and between a tag's attributes. */
const COLLAPSED = { text: '\n', tag: ' ' };

const SPACE = /\s+/y;
/** The start of a start tag (`<name`) or of an end tag (`</name`). */
const TAG = /<(\/?)([a-zA-Z][\w-]*)/y;
/** A run of text with no tag and no whitespace in it, or a `<` that starts no tag. */
const WORD = /[^<\s]+|</y;
/** A run of a tag's text with no quote, no `>` and no whitespace in it. */
const NAME = /[^"'>\s]+/y;
/** A quoted value up to its closing quote, by the quote; a backslash escapes the character after it. */
const QUOTED = { '"': /(?:\\[^]?|[^\\"])*/y, "'": /(?:\\[^]?|[^\\'])*/y };

/** The match of the sticky `re` at index `i` of `s`, or null. */
function matchAt(re, s, i) {
  re.lastIndex = i;
  return re.exec(s);
}

/**
 * Reads the HTML of one template, a literal part after another: where it stands (text, a tag,
 * a value in quotes or a comment) and the KEEP elements open carry from one part to the next.
 */
class Reader {
  /** @type {'text' | 'tag' | 'comment' | '"' | "'"} */
  place = 'text';
  /** The KEEP elements this template opened and has not closed. */
  open = [];
  /** The KEEP element whose start tag is being read. */
  opening = null;

  /** `keep`: the KEEP elements open around the template. */
  constructor(keep) {
    this.keep = keep;
  }

  /** The KEEP elements open where the reader stands, around the template and in it. */
  get depth() {
    return this.keep + this.open.length;
  }

  /**
   * The literal part `raw`, token by token. A run of whitespace that the browser collapses has
   * `space`: 'text' in text outside every KEEP element, 'tag' between a tag's attributes.
   * @returns {Generator<{ text: string; space?: 'text' | 'tag' }>}
   */
  *tokens(raw) {
    for (let i = 0; i < raw.length;) {
      const token = this.token(raw, i);
      i += token.text.length;
      yield token;
    }
  }

  token(raw, i) {
    switch (this.place) {
      case 'text':
        return this.text(raw, i);
      case 'tag':
        return this.tag(raw, i);
      case 'comment':
        return this.comment(raw, i);
      default:
        return this.quoted(raw, i);
    }
  }

  text(raw, i) {
    if (raw.startsWith('<!--', i)) {
      this.place = 'comment';
      return { text: '<!--' };
    }
    const tag = matchAt(TAG, raw, i);
    if (tag) {
      this.begin(tag[1] === '/', tag[2].toLowerCase());
      this.place = 'tag';
      return { text: tag[0] };
    }
    const space = matchAt(SPACE, raw, i);
    if (space) return this.depth ? { text: space[0] } : { text: space[0], space: 'text' };
    return { text: matchAt(WORD, raw, i)[0] };
  }

  /** A tag begins: an end tag closes the innermost KEEP element when it names it; a KEEP element's start tag opens it at its `>`. */
  begin(end, name) {
    if (!KEEP.has(name)) return;
    if (!end) this.opening = name;
    else if (this.open.at(-1) === name) this.open.pop();
  }

  tag(raw, i) {
    const c = raw[i];
    if (c === '"' || c === "'") {
      this.place = c;
      return { text: c };
    }
    if (c === '>') {
      // `/>` ends a tag that opens nothing.
      if (this.opening && raw[i - 1] !== '/') this.open.push(this.opening);
      this.opening = null;
      this.place = 'text';
      return { text: c };
    }
    const space = matchAt(SPACE, raw, i);
    if (space) return { text: space[0], space: 'tag' };
    return { text: matchAt(NAME, raw, i)[0] };
  }

  quoted(raw, i) {
    const quote = this.place;
    const text = matchAt(QUOTED[quote], raw, i)[0];
    if (raw[i + text.length] !== quote) return { text };
    this.place = 'tag';
    return { text: text + quote };
  }

  comment(raw, i) {
    const end = raw.indexOf('-->', i);
    if (end < 0) return { text: raw.slice(i) };
    this.place = 'text';
    return { text: raw.slice(i, end + 3) };
  }
}

/** A token as it is minified: a run of whitespace with a line break collapses where the browser collapses it. */
const minified = ({ text, space }) => (space && text.includes('\n') ? COLLAPSED[space] : text);

/**
 * One template's literal parts, minified in order; `keep` is the depth of KEEP elements open
 * around the template. Returns the new parts, and the depth of KEEP elements open before each
 * expression (index i: the expression after part i).
 */
export function minifyHtmlParts(parts, keep = 0) {
  const reader = new Reader(keep);
  const depths = [];
  const out = parts.map((raw) => {
    const part = Array.from(reader.tokens(raw), minified).join('');
    depths.push(reader.depth);
    return part;
  });
  return { parts: out, keep: depths.slice(0, -1) };
}

/** Whether `node` is an `html` or `svg` tagged template. */
const isMarkup = (node) =>
  ts.isTaggedTemplateExpression(node) && ts.isIdentifier(node.tag) && (node.tag.text === 'html' || node.tag.text === 'svg');

/** [start, end) of the raw text of each literal part of the template `t`, without its `, ${ and }. */
function literalRanges(t, sf) {
  if (ts.isNoSubstitutionTemplateLiteral(t)) return [[t.getStart(sf) + 1, t.end - 1]];
  return [
    [t.head.getStart(sf) + 1, t.head.end - 2],
    ...t.templateSpans.map((s) => [s.literal.getStart(sf) + 1, s.literal.end - (ts.isTemplateTail(s.literal) ? 1 : 2)]),
  ];
}

/** `code` (TypeScript or JavaScript) with the text of every `html` and `svg` tagged template minified. */
export function minifyHtmlTemplates(code, fileName = 'x.ts') {
  const sf = ts.createSourceFile(fileName, code, ts.ScriptTarget.Latest, true);
  /** @type {[number, number, string][]} */
  const edits = [];
  const visit = (node, keep) => {
    if (!isMarkup(node)) {
      ts.forEachChild(node, (n) => visit(n, keep));
      return;
    }
    const t = node.template;
    const ranges = literalRanges(t, sf);
    const { parts, keep: inner } = minifyHtmlParts(
      ranges.map(([a, b]) => code.slice(a, b)),
      keep,
    );
    ranges.forEach(([a, b], i) => {
      if (parts[i] !== code.slice(a, b)) edits.push([a, b, parts[i]]);
    });
    if (!ts.isNoSubstitutionTemplateLiteral(t)) t.templateSpans.forEach((s, i) => visit(s.expression, inner[i]));
  };
  visit(sf, 0);
  let out = code;
  for (const [a, b, s] of edits.sort((x, y) => y[0] - x[0])) out = out.slice(0, a) + s + out.slice(b);
  return out;
}

/** @returns {import('vite').Plugin} */
export function minifyHtml() {
  return {
    name: 'contraagent-minify-html',
    enforce: 'pre',
    transform(code, id) {
      if (!/\/packages\/[^/]+\/src\/.*\.ts$/.test(id) || !/\b(html|svg)`/.test(code)) return null;
      return { code: minifyHtmlTemplates(code, id), map: null };
    },
  };
}
