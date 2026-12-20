// What `<cae-transcript>` shows: a conversation with an agent in sections (one
// session each), each a list of items on one line of time: messages,
// reasoning, lines and tool cards.
import type { Tone } from '../core/tone.js';

/** A page a tool returned (a web search's results). */
export interface ToolLink {
  title: string;
  url: string;
}

/** One tool call: the card that opens on its start and shows its result. */
export interface ToolCard {
  type: 'tool';
  id: string;
  name: string;
  /**
   * The card's glyph: `bash`, `read`, `grep`, `glob`, `edit`, `write`, `task`
   * or `agent`; any other key shows ⚒. A web search (`query`) and a page read
   * (`page`) have their own. Set as `data-tool` on the card. Three or more
   * `read`, `grep` and `glob` calls in a row that all returned (`ok`) fold
   * into one line.
   */
  icon: string;
  /** One line: the command, pattern, path or URL. */
  summary: string;
  /** The summary in full, its tooltip, when `summary` shortens it (a path relative to the session's working directory). */
  full?: string;
  /** Why the call was made, beside the summary. */
  intent?: string;
  /** A web search's query: shown above the pages it returned (`links`). */
  query?: string;
  /** A page the call read: its URL, a link when it is http(s). */
  page?: string;
  /** The command in full, above the output (not for a `query` or a `page`). */
  body?: string;
  /** The result; null while the call runs. */
  output: string | null;
  status: 'running' | 'ok' | 'error';
  /** The pages the call returned: listed as links, and counted beside the summary. */
  links?: readonly ToolLink[];
}

export type TranscriptItem =
  /** A prompt sent to the agent: its length, the start of it as a tooltip. */
  | { type: 'prompt'; id: string; text: string }
  /** The agent's answer, in markdown. */
  | { type: 'message'; id: string; text: string }
  /** The model's reasoning, in markdown. */
  | { type: 'reasoning'; id: string; text: string }
  /** Something that happened in the session: a glyph, a title and a detail. */
  | { type: 'event'; id: string; icon: string; title: string; text?: string }
  /** A line of the agent's own log, about its session: muted, on one line. */
  | { type: 'line'; id: string; text: string }
  | ToolCard;

/** A labelled value in a section's head (who ran it). */
export interface TranscriptTag {
  label: string;
  value: string;
  tip?: string;
  /** `mono`: the value in the monospace font; `quiet`: monospace, muted and without a background. */
  look?: 'mono' | 'quiet';
  /** The value says what it is where it stands (a model's name): the label is not shown, and a screen reader still reads it. */
  bare?: boolean;
}

/** A folded text in a section's head: code (a command line) or prose (a prompt, drawn by `renderDetail`). */
export interface TranscriptDetail {
  id: string;
  summary: string;
  text: string;
  code?: boolean;
  /** The name of the button that copies `text` while it is open ("Copy prompt"); without it, no such button. */
  copy?: string;
}

export interface TranscriptSection {
  id: string;
  /** Its name in the section picker. */
  title: string;
  /** Short facts after the title in the picker (a model). */
  facts?: readonly string[];
  /** How the section ended, in the picker: ✓ with tone `done`, else ✕; `text` for screen readers, `tip` as its tooltip. */
  verdict?: { tone: Tone; text: string; tip?: string };
  /** The section is still being written: a dot in the picker. */
  active?: boolean;
  /** The model the session waits for: named at the live end while no tool call runs. */
  model?: string;
  /** Facts at the head of the section (who ran it). */
  tags?: readonly TranscriptTag[];
  /** Folded texts at the head of the section. */
  details?: readonly TranscriptDetail[];
  items: readonly TranscriptItem[];
  /** After the items: how the section ended, and a list (errors) or a note. */
  footer?: { tone: Tone; title: string; list?: readonly string[]; note?: string };
}

/** Where the reader was in a transcript. */
export interface TranscriptScroll {
  /** Following the end. */
  stick: boolean;
  top: number;
}

/**
 * Where a host keeps what the reader did across visits: the open tool cards
 * and folded runs of calls, and the scroll position. Without one, they last as
 * long as the element. The folded runs are kept as `group:<first card's id>`,
 * and the switch that opens all of them as `groups`.
 */
export interface TranscriptMemory {
  isOpen(id: string): boolean;
  setOpen(id: string, open: boolean): void;
  /** The position to restore when the content first arrives; undefined: the end. */
  scroll(): TranscriptScroll | undefined;
  setScroll(at: TranscriptScroll): void;
}

export interface TranscriptStrings {
  /** The section picker's accessible name (not shown). */
  sections: string;
  /** The section picker's tooltip. */
  sectionsTip: string;
  /** The button above the content when `earlier` is above 0. */
  loadEarlier: (n: number) => string;
  /** The button shown when `n` items arrived below while the reader was scrolled up. */
  newBelow: (n: number) => string;
  /** As `newBelow`, while another section than the latest is shown: it names the latest (its `title`). */
  newSection: (title: string) => string;
  prompt: string;
  /** The name of the agent's messages: their mark's accessible name and tooltip (no head is shown). */
  assistant: string;
  reasoning: string;
  characters: (n: number) => string;
  /** A tool card's name when the call has none. */
  tool: string;
  /** The number of `links` beside a card's summary. */
  results: (n: number) => string;
  done: string;
  failed: string;
  running: string;
  /** A call with no result in a transcript that is not `live`. */
  interrupted: string;
  interruptedTip: string;
  /** The live end while no tool call runs: the session waits for its model (named after it when the section has `model`). */
  waiting: string;
  /** The label of a web search's query. */
  query: string;
  /** The label of a page's URL. */
  page: string;
  /** The fold of a web search's full output under its links. */
  fullText: string;
  showAll: (n: number) => string;
  showLess: string;
  /** A folded run of calls: how many reads (`read`) and how many searches (`grep`, `glob`) it holds, each shown when above 0. */
  reads: (n: number) => string;
  searches: (n: number) => string;
  /** The switch that opens every folded run of calls, and closes them again. */
  expandGroups: string;
  collapseGroups: string;
  /** The failed tool calls of the section shown: `n` of them; `at`, the one shown last (from 1), or 0 before any. */
  failedCalls: (n: number, at: number) => string;
  /** The button beside `failedCalls` that shows the next of them. */
  showNext: string;
  copyCommand: string;
  copyOutput: string;
  /** What a copy button says for a moment after the text was copied, and when the browser did not copy it. */
  copied: string;
  notCopied: string;
}

const plural = (n: number, one: string, many: string) => (n === 1 ? `1 ${one}` : `${n} ${many}`);

export const DEFAULT_TRANSCRIPT_STRINGS: Readonly<TranscriptStrings> = {
  sections: 'Sessions',
  sectionsTip: '',
  loadEarlier: (n) => `Show ${plural(n, 'earlier line', 'earlier lines')}`,
  newBelow: (n) => `Show ${plural(n, 'new event', 'new events')}`,
  newSection: (title) => `Show ${title}`,
  prompt: 'Prompt',
  assistant: 'Assistant',
  reasoning: 'Reasoning',
  characters: (n) => `${n} characters`,
  tool: 'tool',
  results: (n) => plural(n, 'result', 'results'),
  done: 'done',
  failed: 'failed',
  running: 'running',
  interrupted: 'interrupted',
  interruptedTip: 'Ended with no result',
  waiting: 'Waiting for the model',
  query: 'query',
  page: 'page',
  fullText: 'Full text',
  showAll: (n) => `Show all (${n} characters)`,
  showLess: 'Show less',
  reads: (n) => plural(n, 'read', 'reads'),
  searches: (n) => plural(n, 'search', 'searches'),
  expandGroups: 'Expand reads and searches',
  collapseGroups: 'Collapse reads and searches',
  failedCalls: (n, at) =>
    at ? `${at} of ${plural(n, 'failed tool call', 'failed tool calls')}` : plural(n, 'failed tool call', 'failed tool calls'),
  showNext: 'Show next',
  copyCommand: 'Copy command',
  copyOutput: 'Copy output',
  copied: 'Copied',
  notCopied: 'Not copied',
};
