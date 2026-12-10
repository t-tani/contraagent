// A Vite plugin for the built bundles (the monitor's `app.js`, ui's `./bundle`):
// the text of each Lit `css` template in the packages' sources loses its
// comments and its runs of whitespace. The rules stay the same; the minifier
// leaves template text alone, so this is what keeps the indentation out.

/**
 * CSS text without comments, with each run of whitespace one space, none around `{`, `}`, `;`, `,`
 * and `>`, and none after `:`.
 * Quoted strings (`content: '  '`, `"a  b"`) are kept exactly as written; comments go first,
 * so a quote inside a comment does not start a string.
 */
export function minifyCssText(text) {
  return text
    .replace(/\/\*[\s\S]*?\*\//g, '')
    .split(/('(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*")/)
    .map((part, i) =>
      i % 2
        ? part
        : part
            .replace(/\s+/g, ' ')
            .replace(/ ?([{};,>]) ?/g, '$1')
            .replace(/: /g, ':'),
    )
    .join('');
}

/** The index after the `}` that ends the expression whose text starts at `i` of `code`; braces are counted, strings are not read. */
function expressionEnd(code, i) {
  for (let depth = 1; i < code.length && depth; i++) {
    if (code[i] === '{') depth++;
    else if (code[i] === '}') depth--;
  }
  return i;
}

/**
 * The template whose text starts at `start` of `code`, minified: its literal text by
 * minifyCssText, its `${...}` parts as they are. `end` is the index of its closing backtick.
 */
function minifyTemplate(code, start) {
  let text = '';
  let from = start;
  let i = start;
  while (i < code.length && code[i] !== '`') {
    if (code[i] === '\\') i += 2;
    else if (code.startsWith('${', i)) {
      const end = expressionEnd(code, i + 2);
      text += minifyCssText(code.slice(from, i)) + code.slice(i, end);
      from = end;
      i = end;
    } else i++;
  }
  return { text: text + minifyCssText(code.slice(from, i)), end: i };
}

/** `code` with the literal text of every css`...` template minified; the `${...}` parts are kept as they are. */
export function minifyCssTemplates(code) {
  let out = '';
  let last = 0;
  for (const m of code.matchAll(/\bcss`/g)) {
    // A css` in a template already read is part of it.
    if (m.index < last) continue;
    const start = m.index + m[0].length;
    const { text, end } = minifyTemplate(code, start);
    out += code.slice(last, start) + text;
    last = end;
  }
  return out + code.slice(last);
}

/** @returns {import('vite').Plugin} */
export function minifyCss() {
  return {
    name: 'contraagent-minify-css',
    enforce: 'pre',
    transform(code, id) {
      if (!/\/packages\/[^/]+\/src\/.*\.ts$/.test(id) || !code.includes('css`')) return null;
      return { code: minifyCssTemplates(code), map: null };
    },
  };
}
