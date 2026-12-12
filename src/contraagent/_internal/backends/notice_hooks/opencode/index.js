// contraagent's own plugin for opencode: it hands a running task's agent the notices sent to
// the task, as a user message of its session (client.session.promptAsync), which opencode
// gives the model at its next call: after a tool's output, or after a text the model finished,
// before the session goes idle, so that the agent goes on working. Nothing runs while the task
// was sent no notice: its notices log (CONTRAAGENT_NOTICES) exists only once one was sent.
import { spawnSync } from "node:child_process";
import { existsSync } from "node:fs";

function take(point) {
  const log = process.env.CONTRAAGENT_NOTICES;
  if (!log || !existsSync(log)) return "";
  const python = process.env.CONTRAAGENT_PYTHON || "python3";
  const r = spawnSync(python, ["-m", "contraagent", "notice", "take", point, "text"], { encoding: "utf8" });
  return r.status === 0 ? (r.stdout || "").trim() : "";
}

export const ContraagentNotices = async ({ client }) => {
  const hand = async (session, point) => {
    const words = take(point);
    if (!words || !session) return;
    try {
      await client.session.promptAsync({ path: { id: session }, body: { parts: [{ type: "text", text: words }] } });
    } catch {
      // the log holds it as handed: this session is not handed it again
    }
  };
  return {
    "tool.execute.after": async (input) => hand(input.sessionID, "turn"),
    "experimental.text.complete": async (input) => hand(input.sessionID, "final"),
  };
};
