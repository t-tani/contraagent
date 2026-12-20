// A transcript as the reader sees it: one round per launch, each a list of
// items (messages, reasoning, tool calls, session lines). Pure: no DOM. The model is
// mutated in place as pages of events arrive (`StreamController`);
// `transcriptSections` turns it into what `<cae-transcript>` shows.
import {
  knownEvent,
  type KnownTranscriptEvent,
  type LaunchEvent,
  type ToolCallEchoEvent,
  type ToolEndEvent,
  type ToolResultEchoEvent,
  type ToolStartEvent,
  type TranscriptEvent,
} from '@contraagent/api';
import type { ToolCard, TranscriptItem } from '@contraagent/elements/transcript';
import { firstLine } from '../../words/format.js';
import { webResults } from './web.js';
import { launchWho, type Who } from './who.js';

/** One tool call: the card that opens on its start and receives its result. */
export interface ToolItem extends ToolCard {
  /** The call id pairing start and end; '' when the agent sent none. */
  call: string;
  /** The tool's short name (`bash`, `read`, ...). */
  icon: string;
  intent: string;
  /** The command shown in the card's body. */
  body: string;
}

/**
 * What a round shows, as `<cae-transcript>` takes it: the prompt the launch
 * assembled as the agent echoed it, assistant prose accumulated from its deltas
 * (`message`), a turn's closing thinking (`reasoning`), an API request the
 * coding agent sent again (`auto_retry_start`, an `event` whose `text` is the
 * error it got; its title is the reader's word, `transcriptSections`), a
 * session line (`session_line`, a `line`), a tool call.
 */
export type Item = Exclude<TranscriptItem, ToolCard> | ToolItem;

export interface Round {
  id: string;
  /** The launch event that opened it; null for events that came before any launch. */
  launch: LaunchEvent | null;
  who: Who | null;
  items: Item[];
}

export interface Transcript {
  rounds: Round[];
  /** Tool cards by call id. omp reports one call in several event styles, sometimes twice: they all land in one card. */
  tools: Map<string, ToolItem>;
  next: number;
}

export const emptyTranscript = (): Transcript => ({ rounds: [], tools: new Map(), next: 0 });

const SESSION_MODEL = /session init:.*?model=([\w.\-:]+)/;

function newId(t: Transcript): string {
  return `i${t.next++}`;
}

function addRound(t: Transcript, launch: LaunchEvent | null): Round {
  const r: Round = { id: `r${t.rounds.length}`, launch, who: launch ? launchWho(launch) : null, items: [] };
  t.rounds.push(r);
  return r;
}

function currentRound(t: Transcript): Round {
  return t.rounds[t.rounds.length - 1] ?? addRound(t, null);
}

function setToolName(card: ToolItem, name: string | null | undefined): void {
  if (name) card.name = name;
  else if (!card.name) card.name = 'tool';
  card.icon = (card.name.split(/[_:]/).pop() ?? '').toLowerCase();
}

function cardFor(t: Transcript, round: Round, call: string): ToolItem {
  let c = call ? t.tools.get(call) : undefined;
  if (!c) {
    c = {
      type: 'tool',
      id: call ? `call:${call}` : newId(t),
      call,
      name: '',
      icon: '',
      summary: '',
      intent: '',
      body: '',
      output: null,
      status: 'running',
    };
    if (call) t.tools.set(call, c);
    round.items.push(c);
  }
  return c;
}

/** A tool call's start, or an echo of it, on its card: what it runs, until its result has come; after that, a late duplicate may only add the summary. */
function startTool(c: ToolItem, e: ToolCallEchoEvent | ToolStartEvent): void {
  if (c.output !== null) {
    if (!c.summary && e.cmd) c.summary = firstLine(e.cmd);
    return;
  }
  setToolName(c, e.tool);
  c.summary = firstLine(e.cmd);
  c.intent = e.intent || '';
  c.body = e.cmd || c.body;
  if (e.web_query) c.query = e.web_query;
  if (e.web_fetch) c.page = e.web_fetch;
}

/** A tool call's result, or an echo of it, on its card; a repeated, empty result does not blank the real one. */
function endTool(c: ToolItem, e: ToolEndEvent | ToolResultEchoEvent): void {
  if (c.output !== null && !e.out) return;
  setToolName(c, e.tool);
  c.status = e.err ? 'error' : 'ok';
  if (!c.summary && c.body) c.summary = firstLine(c.body);
  c.output = e.out || '(no output)';
  if (c.query) c.links = webResults(c.output);
}

/** A session line in the round; a session's start names the round's model when its launch did not. */
function addSessionLine(t: Transcript, r: Round, text: string): void {
  const model = SESSION_MODEL.exec(text)?.[1];
  if (model) {
    r.who ??= { agent: '', model: '', role: '' };
    if (!r.who.model) r.who.model = model;
  }
  r.items.push({ type: 'line', id: newId(t), text: text.replace(/\s+/g, ' ').trim() });
}

/** Assistant prose: a delta grows the message the round ends with, or starts one. */
function addDelta(t: Transcript, r: Round, delta: string): void {
  const last = r.items[r.items.length - 1];
  if (last?.type === 'message') last.text += delta;
  else r.items.push({ type: 'message', id: newId(t), text: delta });
}

/** Fold one event into the transcript; whether it showed something. */
function applyEvent(t: Transcript, e: KnownTranscriptEvent): boolean {
  if (e.type === 'launch') {
    addRound(t, e);
    return true;
  }
  const r = currentRound(t);
  switch (e.type) {
    case 'message_start':
    case 'message_end':
      if (e.role !== 'user' || !e.text) return false;
      r.items.push({ type: 'prompt', id: newId(t), text: e.text });
      return true;
    case 'turn_end':
      if (!e.thinking) return false;
      r.items.push({ type: 'reasoning', id: newId(t), text: e.thinking });
      return true;
    case 'acall':
    case 'tool_execution_start':
    case 'tool_execution_update':
      startTool(cardFor(t, r, e.call), e);
      return true;
    case 'aresult':
    case 'tool_execution_end':
      endTool(cardFor(t, r, e.call), e);
      return true;
    case 'message_update':
      if (!e.delta) return false;
      addDelta(t, r, e.delta);
      return true;
    case 'auto_retry_start':
      r.items.push({ type: 'event', id: newId(t), icon: 'retry', title: '', text: e.err ?? '' });
      return true;
    case 'session_line':
      addSessionLine(t, r, e.text || '');
      return true;
  }
}

/**
 * Fold `events` into the transcript. Returns how many of them showed something
 * (a reader scrolled away is told that many arrived).
 */
export function applyEvents(t: Transcript, events: readonly TranscriptEvent[]): number {
  let shown = 0;
  for (const raw of events) {
    const e = knownEvent(raw);
    if (e && applyEvent(t, e)) shown++;
  }
  return shown;
}
