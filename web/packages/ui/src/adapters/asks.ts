// The questions a task asked the flow code: which one it waits on.
import type { TaskAsk } from '@contraagent/api';

/** The question a task that waits for an answer waits on: its latest life's newest question with no answer; null when the run has not told it yet. */
export function awaitedQuestion(asks: readonly TaskAsk[]): TaskAsk | null {
  const latest = Math.max(...asks.map((q) => q.life));
  return asks.findLast((a) => a.life === latest && !a.answer) ?? null;
}
