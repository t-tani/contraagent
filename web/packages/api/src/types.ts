// Names for the generated schema types. `schema.ts` is generated from the
// monitor's OpenAPI document (`pnpm gen`); everything here is an alias of it.
import type { components } from './schema.js';

type S = components['schemas'];

export type { components, paths } from './schema.js';

/** A JSON object whose keys a domain chooses (a panel's body, a contract file's content). */
export type JsonObject = Record<string, unknown>;

export type Info = S['Info'];
/** What an export holds (`Info.export`): set only when the monitor reads one. */
export type ExportInfo = S['ExportInfo'];
export type PanelInfo = S['PanelInfo'];
export type RunSummary = S['RunSummary'];
export type Hosts = S['Hosts'];
export type HostSummary = S['HostSummary'];
export type AccountQuota = S['AccountQuota'];
/** What the runs of a period add up to (`/api/trends`). */
export type Trends = S['Trends'];
export type TrendKind = S['TrendKind'];
export type TrendQuota = S['TrendQuota'];
export type TrendRun = S['TrendRun'];
/** Which runs `/api/trends` sums: days `from` to `to` (YYYY-MM-DD) in the time zone `tz`, of one `run_group`. */
export interface TrendsQuery {
  from?: string;
  to?: string;
  tz?: string;
  run_group?: string;
}

export type JournalRow = S['JournalRow'];
/** How one attempt ended (`JournalRow.stop`): a `Stop` of the Python package, or `skipped`. */
export type Stop = JournalRow['stop'];
export type Hop = S['Hop'];
export type SkippedHop = S['SkippedHop'];
/** How a worker confined a hop's launch (`Hop.confinement`). */
export type HopConfinement = S['HopConfinement'];
export type RefusedRequest = S['RefusedRequest'];
/** Why a credential rests (a cap, the quota rule, or a refused launch): what a `SkippedHop` and a `CredentialRest` share. */
export type Rest = Pick<S['SkippedHop'], 'credential' | 'window' | 'pct' | 'cap' | 'rule' | 'until' | 'stop' | 'agent' | 'model'>;
export type TokenUsage = S['TokenUsage'];
export type QuotaReading = S['QuotaReading'];
export type JournalPage = S['JournalPage'];

export type Executor = NonNullable<S['PlanNode']['executor']>;

export type Plan = S['Plan'];
export type PlanNode = S['PlanNode'];
export type PlanGroup = S['PlanGroup'];
export type DeferralCause = S['DeferralCause'];
export type QuotaCap = S['QuotaCap'];
export type CredentialRest = S['CredentialRest'];
export type ModelUsage = S['ModelUsage'];
export type ServiceSpan = S['ServiceSpan'];
/** A run's run spend cap and what the run spent of it (`Plan.run_spend`). */
export type RunSpendCap = S['RunSpendCap'];
export type PreflightRecord = S['PreflightRecord'];
export type DroppedRoute = S['DroppedRoute'];
export type Substitution = S['Substitution'];
export type KeptKind = S['KeptKind'];
export type TaskState = PlanNode['state'];
/** The cause of a task's cancel (`cancels.jsonl`): `flow`, it holds in every later invocation; `redone`, its flow call had received a result that a resume redoes before it, so it held in its invocation only and a resume runs the task again. */
export type CancelCause = NonNullable<PlanNode['cancelled_cause']>;
export type Frame = S['Frame'];
export type Loop = S['Loop'];
export type FlowCallNode = S['FlowCallNode'];
export type ArrivalOrder = S['ArrivalOrder'];
export type ArrivalOrderItem = S['ArrivalOrderItem'];
export type FlowState = FlowCallNode['state'];
export type TimeBoxRecord = S['TimeBoxRecord'];
/** The tasks a run is expected to create and has not yet, from an earlier run of its flow; a display only. */
export type Forecast = S['Forecast'];
export type ForecastEntry = S['ForecastEntry'];

export type Outputs = S['Outputs'];
export type OutputTally = S['OutputTally'];
export type ContractRecord = S['ContractRecord'];
export type ContractSpec = S['ContractSpec'];
export type ContractField = S['ContractField'];
export type ContractStatus = NonNullable<ContractSpec['status']>;
export type FileView = S['FileView'];

export type TaskDefinition = S['TaskDefinition'];
export type DefinitionFile = S['DefinitionFile'];

export type CursorView = S['CursorView'];
export type UnitPosition = S['UnitPosition'];

export type Procs = S['Procs'];
export type ProcNode = S['ProcNode'];
export type AgentProcess = S['AgentProcess'];
export type InflightPythonTask = S['InflightPythonTask'];

export type TaskDetail = S['TaskDetail'];
export type TaskLaunch = S['TaskLaunch'];
export type TaskIO = S['TaskIO'];
export type UpstreamTask = S['UpstreamTask'];
export type DownstreamTask = S['DownstreamTask'];
/** How a task is joined to an earlier one: given its output (`given_from`), waiting for it only (`after`), created after its result (`created_from`). */
export type Lineage = NonNullable<UpstreamTask['lineage']>[number];
/** An input file among a task's params, with the task whose output it is and its check at the start. */
export type TaskInputFile = S['TaskInputFile'];
export type InputFileCheck = TaskInputFile['check'];
/** One life of a task's emitted rows: its rows in the order emitted, and whether it ended. */
export type EmittedLife = S['EmittedLife'];
/** A row a task emitted: its number in its life, the attempt and session that emitted it, when, and its JSON. */
export type EmittedRow = S['EmittedRow'];
/** A notice sent to a task, or one of flow code that was refused, with each session it was handed to. */
export type TaskNotice = S['TaskNotice'];
export type NoticeHanding = S['NoticeHanding'];
/** Who sent a notice: a person (`contraagent notice send`) or flow code (`Pending.notify`). */
export type NoticeSender = TaskNotice['sender'];
/**
 * Why a notice of flow code was refused: the task's life ended, it held the most notices, the text was too long, or
 * the life held a notice of its id with another text.
 */
export type NoticeRefusal = NonNullable<TaskNotice['refused']>;
/** What became of a notice of flow code: a session took it, its life ended first, or its refusal. */
export type NoticeOutcome = NonNullable<TaskNotice['outcome']>;
/** A question a task's coding agent asked flow code while it ran, with its answer; null while none was sent. */
export type TaskAsk = S['TaskAsk'];
/** The answer to a question: flow code's value, the run's with no value, or one refused, with each session it was handed to. */
export type TaskAnswer = S['TaskAnswer'];
export type AnswerHanding = S['AnswerHanding'];
/** Why the run answered with no value: no flow call read the task's questions (`no_reader`), or nothing else would answer (`no_answer`). */
export type AnswerNoValue = NonNullable<TaskAnswer['no_value']>;

// --- transcripts -----------------------------------------------------------

export type StreamPage = S['StreamPage'];
export type LaunchEvent = S['LaunchEvent'];
export type MessageUpdateEvent = S['MessageUpdateEvent'];
export type ToolStartEvent = S['ToolStartEvent'];
export type ToolEndEvent = S['ToolEndEvent'];
export type ToolCallEchoEvent = S['ToolCallEchoEvent'];
export type ToolResultEchoEvent = S['ToolResultEchoEvent'];
/** Named apart from the DOM's `MessageEvent`. */
export type TranscriptMessageEvent = S['MessageEvent'];
/** A line about the coding agent's session, not its conversation: its start, a retry, an error. */
export type SessionLineEvent = S['SessionLineEvent'];
export type RetryEvent = S['RetryEvent'];
export type OtherEvent = S['OtherEvent'];

/** One transcript event as the wire carries it: a known model, or an `OtherEvent`. */
export type TranscriptEvent = StreamPage['events'][number];

/** The transcript events the monitor renders, discriminated by `type`. */
export type KnownTranscriptEvent =
  | LaunchEvent
  | MessageUpdateEvent
  | ToolStartEvent
  | ToolEndEvent
  | ToolCallEchoEvent
  | ToolResultEchoEvent
  | TranscriptMessageEvent
  | SessionLineEvent
  | RetryEvent;

const KNOWN_TYPES: ReadonlySet<string> = new Set<KnownTranscriptEvent['type']>([
  'launch',
  'message_update',
  'tool_execution_start',
  'tool_execution_update',
  'tool_execution_end',
  'acall',
  'aresult',
  'message_start',
  'message_end',
  'turn_end',
  'session_line',
  'auto_retry_start',
]);

/** The event as one of the known models, or null for any other `type`. */
export function knownEvent(e: TranscriptEvent): KnownTranscriptEvent | null {
  return KNOWN_TYPES.has(e.type) ? (e as KnownTranscriptEvent) : null;
}

// --- live feeds --------------------------------------------------------------

/** One message of `/events?run=`: `event` is the SSE event name, `data` its parsed JSON. */
export type RunMessage = S['RunEvent'];
// `PanelMessage` is the one whose `event` is a plain string; every other row
// would also fit its shape, so it is told apart by that, not with `Exclude`.
type FixedRunMessage = RunMessage extends infer M ? (M extends { event: infer E } ? (string extends E ? never : M) : never) : never;
export type PanelEventName = `panel:${string}`;
/** A panel's message (its body, `PanelBody`), with its event name typed. */
export interface PanelMessage extends Omit<S['PanelMessage'], 'event'> {
  event: PanelEventName;
}
/** A run feed message with every `event` name a literal (or `panel:<name>`). */
export type RunFeedMessage = FixedRunMessage | PanelMessage;
/** The SSE event names with a fixed meaning, and what each one carries. */
export type RunEventData = { [M in FixedRunMessage as M['event']]: M['data'] };
export type RunEventName = keyof RunEventData;

export type StreamMessage = S['StreamMessage'];
