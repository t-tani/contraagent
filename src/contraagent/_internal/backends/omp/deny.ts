// contraagent's own omp extension: the tools a task may not use (`disallowed_tools`), denied
// inside omp. The omp backend loads it (`-e`) into a launch whose task denies a tool, with the
// rules in CONTRAAGENT_OMP_DENY as JSON (`backends/omp/deny.py`, `rules`, which documents
// each field). A
// whole tool is removed from the tools the model is offered when the session starts, and
// every call is checked before it runs (`tool_call`): a denied one is blocked, and the model
// is told which rule denied it.
import { homedir } from "node:os";
import { join, resolve } from "node:path";

type Rule = {
  rule: string;
  tools?: string[];
  prefix?: string;
  command?: string;
  path?: string;
  created?: boolean;
  schemes?: string[];
  host?: string;
};
type Input = Record<string, unknown>;
// A file a call names, and whether the call creates it.
type Named = { path: string; created: boolean };

const RULES: Rule[] = (() => {
  try {
    const parsed = JSON.parse(process.env.CONTRAAGENT_OMP_DENY ?? "[]");
    return Array.isArray(parsed) ? parsed : [];
  } catch {
    return [];
  }
})();

// A rule that names a tool whole, and nothing of what the tool is given.
function whole(r: Rule): boolean {
  return r.command === undefined && r.path === undefined && r.schemes === undefined;
}

function names(r: Rule, tool: string): boolean {
  return (r.tools ?? []).includes(tool) || (r.prefix !== undefined && tool.startsWith(r.prefix));
}

// Each command of a shell line: the parts between `&&`, `||`, `;`, `|`, `&` and line ends.
function commands(line: string): string[] {
  return line
    .split(/&&|\|\||[;|&\n]/)
    .map(part => part.trim())
    .filter(part => part.length > 0);
}

function absolute(path: string, cwd: string): string {
  if (path === "~" || path.startsWith("~/")) return join(homedir(), path.slice(1));
  return resolve(cwd, path);
}

// A path as an edit names it: a JSON string when it is quoted.
function unquoted(given: string): string {
  if (!given.startsWith('"')) return given;
  try {
    const path = JSON.parse(given);
    return typeof path === "string" ? path : given;
  } catch {
    return given;
  }
}

// The files an edit's one `input` text names, in omp's edit modes that give an edit one (checked against omp
// 19.6's `editGrammar` and `editDescription` of each): `sloppy` (`@@:open PATH`), `apply_patch` (`*** Add File:
// PATH` and the others, and `*** Move to: PATH`), `hashline` (`[PATH#TAG]` and `MV PATH`) and `magic` (`# PATH`):
// each file it changes, deletes or moves, and where it moves one. It creates a file an `apply_patch` adds and the
// file at the path an edit moves one to; `sloppy`, `hashline` and `magic` change existing files only.
function editFiles(text: string): Named[] {
  const lines = text.split(/\r\n|\r|\n/);
  const filled = lines.filter(line => line.trim() !== "");
  const first = filled[0] ?? "";
  const head = first.trim() === "*** Begin Patch" ? filled[1] ?? "" : first;
  const found: Named[] = [];
  if (/^@@:(?:begin$|open(?: |$))/.test(first)) {
    for (const line of lines) {
      if (line === "@@:end") break;
      if (!line.startsWith("@@:open ")) continue;
      // omp reads no file from a header that ends in the word `all`: the path is held with the word and without it
      const path = line.slice("@@:open ".length).trim();
      found.push({ path, created: false }, { path: path.replace(/\s+all$/i, ""), created: false });
    }
  } else if (/^\*\*\* (?:Add|Update|Delete) File: /.test(head) || /^\[.+\]\s*$/.test(head)) {
    for (const line of lines) {
      const patched = /^\*\*\* (Add File|Update File|Delete File|Move to): (.+?)\s*$/.exec(line);
      const moved = /^MV (.+?)\s*$/.exec(line);
      const header = /^\[(.+?)(?:#[0-9A-Fa-f]{4})?\]\s*$/.exec(line);
      if (patched) found.push({ path: patched[2], created: patched[1] === "Add File" || patched[1] === "Move to" });
      else if (moved) found.push({ path: moved[1], created: true });
      else if (header) found.push({ path: header[1], created: false });
    }
  } else {
    let fenced = false;
    for (const line of lines) {
      const heading = fenced ? null : /^# +(\S.*?)\s*$/.exec(line);
      if (heading) found.push({ path: heading[1], created: false });
      else if (/^\s*```/.test(line)) fenced = !fenced;
    }
  }
  return found.map(f => ({ ...f, path: unquoted(f.path) })).filter(f => f.path !== "");
}

// The files an edit of omp's `patch` mode names besides its `path` (checked against omp 19.6's schema of the mode
// and what its `editInspect` reads of one): `path` too when an entry of `edits` creates it (`op: "create"`), and
// the path an update moves it to (`rename`, read for any `op` but `create` and `delete`), which it creates.
function patchModeFiles(path: string, edits: unknown[]): Named[] {
  const found: Named[] = [];
  for (const given of edits) {
    const entry = (typeof given === "object" && given !== null ? given : {}) as Input;
    if (entry.op === "create") found.push({ path, created: true });
    else if (entry.op !== "delete" && typeof entry.rename === "string") found.push({ path: entry.rename, created: true });
  }
  return found;
}

// The files a call names: `path`, `paths` and `file_path`, the files an edit's `input` names (`editFiles`), and
// those of an edit's `edits` (`patchModeFiles`).
function named(input: Input): Named[] {
  const found: Named[] = [];
  for (const key of ["path", "file_path"]) if (typeof input[key] === "string") found.push({ path: input[key] as string, created: false });
  if (Array.isArray(input.paths)) for (const p of input.paths) if (typeof p === "string") found.push({ path: p, created: false });
  if (typeof input.input === "string") found.push(...editFiles(input.input));
  if (typeof input.path === "string" && Array.isArray(input.edits)) found.push(...patchModeFiles(input.path, input.edits));
  return found.filter(f => f.path !== "");
}

// The paths of `files`, each also without a line selector (`file.ts:10-20`), resolved against the session's
// directory.
function paths(files: Named[], cwd: string): string[] {
  const out: string[] = [];
  for (const { path: p } of files) {
    if (/^[a-z][a-z0-9+.-]*:\/\//i.test(p)) continue;
    out.push(absolute(p, cwd), absolute(p.replace(/:[^/]*$/, ""), cwd));
  }
  // The rules write a path with `/` between its parts, on Windows too.
  return out.map(p => p.replace(/\\/g, "/"));
}

function url(input: Input): URL | undefined {
  const p = input.path;
  if (typeof p !== "string" || !/^[a-z][a-z0-9+.-]*:\/\//i.test(p)) return undefined;
  try {
    return new URL(p);
  } catch {
    return undefined;
  }
}

function denies(r: Rule, tool: string, input: Input, cwd: string): boolean {
  if (!names(r, tool)) return false;
  if (r.schemes !== undefined) {
    const u = url(input);
    if (u === undefined || !r.schemes.includes(u.protocol.replace(/:$/, ""))) return false;
    if (r.host === undefined) return true;
    const host = u.hostname.toLowerCase();
    return host === r.host || host.endsWith(`.${r.host}`);
  }
  if (r.command !== undefined) {
    const re = new RegExp(r.command);
    return commands(String(input.command ?? "")).some(c => re.test(c));
  }
  if (r.path !== undefined) {
    const re = new RegExp(r.path);
    // A rule that holds created files holds no file the call only changes, deletes or moves away.
    return paths(named(input).filter(f => f.created || !r.created), cwd).some(p => re.test(p));
  }
  return true;
}

export default function (pi: any): void {
  if (!RULES.length) return;
  pi.on("session_start", async () => {
    const wholes = RULES.filter(whole);
    if (!wholes.length) return;
    const active: string[] = pi.getActiveTools();
    const kept = active.filter(tool => !wholes.some(r => names(r, tool)));
    if (kept.length !== active.length) await pi.setActiveTools(kept);
  });
  pi.on("tool_call", async (event: any, ctx: any) => {
    const input = (event.input ?? {}) as Input;
    const cwd = String(ctx?.cwd ?? process.cwd());
    for (const r of RULES) {
      if (denies(r, String(event.toolName), input, cwd)) {
        return { block: true, reason: `denied by the task's disallowed_tools: ${r.rule}` };
      }
    }
  });
}
