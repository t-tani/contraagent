// A task's transcript as it arrives: a saved one folded at once, or one tailed
// from the monitor's stream feed (`openStreamFeed`), page by page, with "load
// earlier" through the client. The host re-renders on every page.
import { openStreamFeed, type MonitorClient, type StreamPage, type TranscriptEvent, type Unsubscribe } from '@contraagent/api';
import type { ReactiveController, ReactiveControllerHost } from 'lit';
import { applyEvents, emptyTranscript, type Transcript } from '../adapters/transcript/model.js';

/** How far back "load earlier" reaches, in transcript lines. */
const EARLIER_LINES = 3000;

/** What to load: a saved transcript, or the transcript of task `stream` in `run`, tailed from `baseUrl`. */
export type StreamSource = { events: readonly TranscriptEvent[] } | { run: string; stream: string; baseUrl: string };

export class StreamController implements ReactiveController {
  model: Transcript = emptyTranscript();
  /** The events the model was folded from, in order: the model is folded again from them with the earlier ones before. */
  private events: TranscriptEvent[] = [];
  /** Transcript lines before the first page that are not loaded. */
  behind = 0;
  /** The events shown so far: the pages' events that showed something. */
  count = 0;
  /** The first page has arrived (a saved transcript: at once). */
  ready = false;
  /** Changes with every page, and with every load. */
  version = 0;
  /** Changes with every load: a new transcript, or the same one after the host was attached again. */
  generation = 0;
  /** The key of what is loaded (`load`); '' after the host was detached. */
  loaded = '';
  private close: Unsubscribe | null = null;

  constructor(private readonly host: ReactiveControllerHost) {
    host.addController(this);
  }

  /** The feed is open: the transcript is being tailed. */
  get tailing(): boolean {
    return this.close !== null;
  }

  hostDisconnected(): void {
    this.stop();
    this.loaded = '';
  }

  private stop(): void {
    this.close?.();
    this.close = null;
  }

  /** Start over with `source` (none: an empty transcript); `key` names it for `loaded`. */
  load(key: string, source: StreamSource | null): void {
    this.stop();
    this.loaded = key;
    this.generation++;
    this.version++;
    this.model = emptyTranscript();
    this.events = [];
    this.behind = 0;
    this.count = 0;
    this.ready = false;
    if (source && 'events' in source) {
      this.events = [...source.events];
      this.count = applyEvents(this.model, source.events);
      this.ready = true;
    } else if (source) {
      const generation = this.generation;
      this.close = openStreamFeed(
        source.run,
        source.stream,
        { message: (page) => this.onPage(page, generation) },
        { baseUrl: source.baseUrl },
      );
    }
  }

  /** More events of the saved transcript loaded last: folded in after the others, the same transcript (no new `generation`). */
  append(events: readonly TranscriptEvent[]): void {
    if (!events.length) return;
    this.events.push(...events);
    this.count += applyEvents(this.model, events);
    this.version++;
  }

  private onPage(page: StreamPage, generation: number): void {
    if (generation !== this.generation) return;
    if (!this.ready && page.behind) this.behind = page.behind;
    this.events.push(...page.events);
    this.count += applyEvents(this.model, page.events);
    this.ready = true;
    this.version++;
    this.host.requestUpdate();
  }

  /**
   * Load the lines before the first one held, up to 3000, page by page, and fold the
   * transcript again with them before the events held (the live pages that arrive
   * meanwhile among them). `behind` changes once they are in, to the lines still before
   * them; when a request fails, it stays as it was.
   */
  async loadEarlier(client: MonitorClient, run: string, stream: string): Promise<void> {
    const generation = this.generation;
    const until = this.behind;
    const from = Math.max(0, until - EARLIER_LINES);
    const earlier: TranscriptEvent[] = [];
    try {
      for (let at = from; at < until;) {
        const page = await client.stream(run, stream, at, until);
        if (generation !== this.generation) return;
        earlier.push(...page.events);
        if (page.end <= at) break; // the log is shorter than it was: what it holds is in
        at = page.end;
      }
    } catch {
      if (generation === this.generation) this.host.requestUpdate();
      return;
    }
    if (generation !== this.generation) return;
    this.events = [...earlier, ...this.events];
    this.model = emptyTranscript();
    this.count = applyEvents(this.model, this.events);
    this.behind = from;
    this.version++;
    this.host.requestUpdate();
  }
}
