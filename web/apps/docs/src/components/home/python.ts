// A line of Python as HTML, its tokens in spans the landing page colours with
// the themes' code tokens (--ca-code-*). Built with the site: no highlighter in the page.

const KEYWORDS = new Set([
  'async',
  'def',
  'await',
  'return',
  'yield',
  'try',
  'except',
  'while',
  'if',
  'else',
  'elif',
  'break',
  'for',
  'in',
  'is',
  'not',
  'and',
  'or',
  'import',
  'from',
  'class',
  'with',
  'as',
  'raise',
  'pass',
  'lambda',
]);
const CONSTANTS = new Set(['True', 'False', 'None']);

const escape = (s: string): string => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
const span = (cls: string, s: string): string => `<span class="t-${cls}">${escape(s)}</span>`;

/** A token: a string, a comment, a number, a name, a run of whitespace, or any other character. */
const TOKEN = /("""[^]*?"""|"[^"\n]*"|'[^'\n]*'|#.*$|\b\d+(?:\.\d+)?\b|[A-Za-z_]\w*|\s+|.)/g;

/** Lines of Python, each highlighted (brackets carry from one line to the next). */
export function highlight(lines: string[]): string[] {
  let depth = 0;
  return lines.map((line) => {
    const [html, after] = highlightLine(line, depth);
    depth = after;
    return html;
  });
}

/**
 * The token's class (its span's `t-<class>`), from the tokens written before and after it and
 * the depth of brackets it stands in; '' for plain text.
 */
function tokenClass(tok: string, prev: string, next: string, depth: number): string {
  if (/^["']/.test(tok)) return 'string';
  if (tok.startsWith('#')) return 'comment';
  if (/^\d/.test(tok)) return 'number';
  if (!/^[A-Za-z_]/.test(tok)) return '';
  if (KEYWORDS.has(tok)) return 'keyword';
  if (CONSTANTS.has(tok)) return 'constant';
  if (prev === 'def' || next === '(') return 'function';
  // A keyword argument: `name=` inside brackets.
  if (next === '=' && depth > 0) return 'name';
  if (/^[A-Z]/.test(tok)) return 'type';
  return '';
}

function highlightLine(line: string, depth: number): [string, number] {
  const parts = line.match(TOKEN) ?? [];
  let out = '';
  let prev = '';
  parts.forEach((tok, i) => {
    if ('([{'.includes(tok)) depth++;
    if (')]}'.includes(tok)) depth--;
    const next = parts.slice(i + 1).find((p) => p.trim() !== '') ?? '';
    const cls = tokenClass(tok, prev, next, depth);
    out += cls ? span(cls, tok) : escape(tok);
    if (tok.trim() !== '') prev = tok;
  });
  return [out, depth];
}
