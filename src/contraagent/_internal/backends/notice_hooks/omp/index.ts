// contraagent's own extension for omp: it hands a running task's agent the notices sent to the
// task, as a steering message (sendUserMessage, deliverAs "steer"), which omp gives the model
// after the turn's tool calls and before its next call; at a turn's end with no tool call it
// keeps the agent working. Nothing runs while the task was sent no notice: its notices log
// (CONTRAAGENT_NOTICES) exists only once one was sent.
import { spawnSync } from "node:child_process";
import { existsSync } from "node:fs";

function take(point: string): string {
  const log = process.env.CONTRAAGENT_NOTICES;
  if (!log || !existsSync(log)) return "";
  const python = process.env.CONTRAAGENT_PYTHON || "python3";
  const r = spawnSync(python, ["-m", "contraagent", "notice", "take", point, "text"], { encoding: "utf8" });
  return r.status === 0 ? (r.stdout || "").trim() : "";
}

export default function (pi: any): void {
  const hand = (point: string) => {
    const words = take(point);
    if (words) void Promise.resolve(pi.sendUserMessage(words, { deliverAs: "steer" })).catch(() => {});
  };
  pi.on("tool_result", async () => hand("turn"));
  pi.on("turn_end", async () => hand("final"));
}
