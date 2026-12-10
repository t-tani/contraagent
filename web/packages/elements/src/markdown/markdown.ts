// Markdown: what model output and text files actually use. Everything is
// escaped first, so nothing the text holds can inject markup; links keep only
// http(s) targets. Returns HTML for `unsafeHTML`.
import { esc } from '../core/format.js';
import { highlight } from './highlight.js';

function mdInline(t: string): string {
  return t
    .replace(/`([^`\n]+)`/g, '<code>$1</code>')
    .replace(/\*\*([^*\n]+)\*\*/g, '<b>$1</b>')
    .replace(/(^|[^*\w])\*([^*\n]+)\*(?!\w)/g, '$1<i>$2</i>')
    .replace(/\[([^\]\n]+)\]\((https?:\/\/[^)\s]+)\)/g, '<a class="lnk" href="$2" target="_blank" rel="noopener">$1</a>');
}

interface Segment {
  t: 'text' | 'code';
  s: string;
  lang?: string;
}

/** Text and fenced code; an unclosed fence (a live stream) runs to the end. */
function mdSplit(text: string): Segment[] {
  const out: Segment[] = [];
  let pos = 0;
  for (;;) {
    const open = text.indexOf('```', pos);
    if (open < 0) {
      out.push({ t: 'text', s: text.slice(pos) });
      return out;
    }
    out.push({ t: 'text', s: text.slice(pos, open) });
    const nl = text.indexOf('\n', open + 3);
    const lang = text.slice(open + 3, nl < 0 ? text.length : nl).trim();
    const start = nl < 0 ? text.length : nl + 1;
    const close = text.indexOf('```', start);
    if (close < 0) {
      out.push({ t: 'code', s: text.slice(start), lang });
      return out;
    }
    out.push({ t: 'code', s: text.slice(start, close), lang });
    pos = close + 3;
  }
}

const TABLE_ROW = /^\s*\|.*\|\s*$/;
/** The row under a table's head: dashes, colons and bars. */
const TABLE_RULE = /^\s*\|[\s:|-]+\|\s*$/;

export function md(text: string | null | undefined): string {
  return mdSplit(String(text || ''))
    .map((seg) => (seg.t === 'code' ? `<pre><code class="hl">${highlight(seg.s, seg.lang)}</code></pre>` : mdBlocks(seg.s)))
    .join('');
}

/** Text outside fences, escaped, as blocks: a table where a row of cells has a rule under it, else one block per line. */
function mdBlocks(text: string): string {
  const lines = esc(text).split('\n');
  const out: string[] = [];
  let k = 0;
  while (k < lines.length) {
    const line = lines[k] ?? '';
    if (TABLE_ROW.test(line) && TABLE_RULE.test(lines[k + 1] ?? '')) {
      let end = k + 2;
      while (end < lines.length && TABLE_ROW.test(lines[end] ?? '')) end++;
      out.push(mdTable(line, lines.slice(k + 2, end)));
      k = end;
    } else {
      out.push(mdLine(line));
      k++;
    }
  }
  return out.join('');
}

/** One line as a block: a heading, a rule, a quote, a list item, a paragraph, or a gap when it is blank. */
function mdLine(line: string): string {
  const heading = /^(#{1,6})\s+(.*)$/.exec(line);
  if (heading) return `<div class="md-h md-h${Math.min(heading[1]!.length, 4)}">${mdInline(heading[2]!)}</div>`;
  if (/^\s*(-{3,}|\*{3,})\s*$/.test(line)) return '<hr class="md-hr">';
  const quote = /^\s*&gt;\s?(.*)$/.exec(line);
  if (quote) return `<div class="md-q">${mdInline(quote[1]!)}</div>`;
  const item = /^\s*[-*]\s+(.*)$/.exec(line);
  if (item) return `<div class="md-li">${mdInline(item[1]!)}</div>`;
  const numbered = /^\s*(\d+)[.)]\s+(.*)$/.exec(line);
  if (numbered) return `<div class="md-li md-ol"><span class="md-n">${numbered[1]}.</span>${mdInline(numbered[2]!)}</div>`;
  return line.trim() === '' ? '<div class="md-gap"></div>' : `<div class="md-p">${mdInline(line)}</div>`;
}

/** A table from its head row and its body rows, each `| a | b |`. */
function mdTable(head: string, rows: readonly string[]): string {
  const row = (line: string, cell: 'th' | 'td') => {
    const cells = line
      .trim()
      .replace(/^\||\|$/g, '')
      .split('|');
    return `<tr>${cells.map((c) => `<${cell}>${mdInline(c.trim())}</${cell}>`).join('')}</tr>`;
  };
  return `<table class="md-t">${row(head, 'th')}${rows.map((r) => row(r, 'td')).join('')}</table>`;
}

/** A markdown file as a person reads it: its `---` front matter as a small table, then the body. */
export function mdFile(text: string | null | undefined, mark?: (html: string) => string): string {
  const src = String(text || '');
  const m = src.match(/^---\n([\s\S]*?)\n---\n?([\s\S]*)$/);
  let front = '';
  let body = src;
  if (m) {
    body = m[2] ?? '';
    const rows = (m[1] ?? '')
      .split('\n')
      .map((l) => l.match(/^([\w-]+):\s*(.*)$/))
      .filter((x): x is RegExpMatchArray => !!x)
      .map(([, k, v]) => `<tr><td class="jmono">${esc(k)}</td><td>${esc(v)}</td></tr>`)
      .join('');
    front = rows ? `<table class="md-front">${rows}</table>` : '';
  }
  const html = md(body);
  return `<div class="md-doc">${front}${mark ? mark(html) : html}</div>`;
}
