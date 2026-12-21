// The events the elements send up. Each crosses shadow roots (`composed`) and
// all but `ca-rounds` and `ca-moment` bubble, so a host listens on any ancestor. An element
// states what the reader asked for; whoever hosts it decides what happens (the
// monitor changes its view route; another page may open its own view).
import type { LaunchEvent } from '@contraagent/api';
import type { ViewRoutePatch, TaskView } from './view-route.js';
import type { ThemeChoice } from '@contraagent/elements/themes';

export interface OpenTaskDetail {
  /** A task key. */
  key: string;
  /** What to show of it; the host's choice when absent. */
  view?: TaskView;
}

export interface SelectRunDetail {
  run: string;
}

export interface FilterDetail {
  kind?: string;
  /** The tasks list's order: a column, `-` before it for the other way; '' the pipeline's order. */
  sort?: string;
  /** A journal stop, or 'bad' for every attempt that did not complete. */
  stop?: string;
  q?: string;
}

/** Where to go; `replace`: in place of where the reader is (a link that named nothing, set right), not a step back can return to. */
export type NavigateDetail = ViewRoutePatch & { replace?: boolean };

export interface ChooseThemeDetail {
  /** The reader's choice: a theme, or `system`. */
  theme: ThemeChoice;
}

export interface ChooseLocaleDetail {
  /** The language the reader chose: a locale code (`en`, `ja`). */
  locale: string;
}

/** What a journal row says about a try (the fields this needs). */
export interface TryResult {
  attempt?: number | null;
  ok: boolean;
  stop: string;
  reason?: string | null;
  /** The models this try went through, one per hop of the failover chain. */
  hops?: readonly { model?: string | null; route?: string | null; stop?: string | null }[] | null;
}

export interface RoundInfo {
  kind: 'try' | 'fixup' | 'switch' | 'answer';
  /** 1-based try number. */
  tryNo: number;
  /** 0 for a try's first answer, else the fix-up's number within its try. */
  fixupNo: number;
  /** 0 for a round that went on after no question, else the answer round's number within its try: the same session resumed once the flow code answered the question it asked. */
  answerNo: number;
  /** 0 for the try's first model, else the model switch's number within the try. */
  hopNo: number;
  /** The model of this round's hop, when the journal names it. */
  model: string;
  /**
   * `ok`: this round's output passed (the try's last round, the try succeeded);
   * `rejected`: a later fix-up in the same try followed it (its output failed its checks);
   * `failed`: the try's last round, and the try failed;
   * `switched`: a model switch followed it (its model stopped, e.g. rate limited);
   * `asked`: an answer round followed it (its agent ended its turn on a question);
   * null: not known yet (running).
   */
  result: 'ok' | 'rejected' | 'failed' | 'switched' | 'asked' | null;
  /** For a switched round: how its model's session ended (a stop value). */
  switchedStop: string;
  /** For a switched round: the model the next session ran on ('' when the journal names none). */
  switchedTo: string;
  /** For a rejected round: the errors the next round was sent back with. */
  rejectedWith: string[];
  /** For a failed round: the journal row of its try. */
  row: TryResult | null;
}

export interface RoundsChangedDetail {
  /** Each round's launch event (null for events before any launch). */
  launches: (LaunchEvent | null)[];
  /** The round shown, 0-based; -1 while there is none. */
  shown: number;
  /** Each round as a try or a fix-up, with its result when known. */
  rounds: RoundInfo[];
}

/** A moment of a run's time axis that the reader points at (`ca-concurrency`). */
export interface MomentDetail {
  /** The moment, epoch ms; null when none is pointed at any longer. */
  at: number | null;
}

/** Every event an element sends, by name. */
export interface CaEventMap {
  /** Open a task: its transcript, or `view` of it. */
  'ca-open-task': OpenTaskDetail;
  /** Switch to another run. */
  'ca-select-run': SelectRunDetail;
  /** Change a list filter. */
  'ca-filter': FilterDetail;
  /** Go elsewhere in the monitor (its own views use this). */
  'ca-navigate': NavigateDetail;
  /** Show another theme (the settings). */
  'ca-choose-theme': ChooseThemeDetail;
  /** Show another language (the settings). */
  'ca-choose-locale': ChooseLocaleDetail;
  /** Close the element (the run picker). */
  'ca-close': Record<string, never>;
  /** A transcript's rounds or its shown round changed; does not bubble (`ca-transcript`). */
  'ca-rounds': RoundsChangedDetail;
  /** The moment read on the time axis changed; does not bubble (`ca-concurrency`, for the timeline that holds it). */
  'ca-moment': MomentDetail;
}

declare global {
  interface HTMLElementEventMap {
    'ca-open-task': CustomEvent<OpenTaskDetail>;
    'ca-select-run': CustomEvent<SelectRunDetail>;
    'ca-filter': CustomEvent<FilterDetail>;
    'ca-navigate': CustomEvent<NavigateDetail>;
    'ca-choose-theme': CustomEvent<ChooseThemeDetail>;
    'ca-choose-locale': CustomEvent<ChooseLocaleDetail>;
    'ca-close': CustomEvent<Record<string, never>>;
    'ca-rounds': CustomEvent<RoundsChangedDetail>;
    'ca-moment': CustomEvent<MomentDetail>;
  }
}

/** Sends `name` from `from`; it bubbles unless `bubbles: false`. */
export function emit<K extends keyof CaEventMap>(
  from: EventTarget,
  name: K,
  detail: CaEventMap[K],
  { bubbles = true }: { bubbles?: boolean } = {},
): void {
  from.dispatchEvent(new CustomEvent(name, { detail, bubbles, composed: true }));
}
