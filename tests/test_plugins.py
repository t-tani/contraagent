"""Plugins: the implementation of an agent task, with hooks declared once for every coding agent."""

import json
import runpy
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

from contraagent import PluginError, agent_task
from contraagent._internal.backends.omp.backend import plugin_extension_args
from contraagent._internal.backends.pi.backend import plugin_args as pi_plugin_args
from contraagent._internal.pipeline.adapter import SpecAdapter
from contraagent._internal.pipeline.graph import Graph
from contraagent._internal.plugins import hooks
from contraagent.backends import Launch, OpencodeBackend
from contraagent.plugins import Plugin, new_plugin


@pytest.fixture
def plugin(tmp_path):
    new_plugin(tmp_path / "plugins" / "summarize")
    return tmp_path / "plugins" / "summarize"


def add_hooks(plugin, text):
    (plugin / "hooks.toml").write_text((plugin / "hooks.toml").read_text(encoding="utf-8") + text, encoding="utf-8", newline="\n")


def test_the_template_is_a_clean_plugin(plugin):
    p = Plugin.load(plugin)
    assert p.lint() == [] and p.roles == ("worker",) and p.resolve_role(None) == "worker"
    assert [h["on"] for h in p.hooks] == ["stop"]
    assert "call validate" in (plugin / "hooks" / "hooks.json").read_text(encoding="utf-8")  # rendered for Claude Code


def test_lint_catches_disagreement(plugin):
    (plugin / "agents" / "worker.md").write_text("---\nname: other\n---\nx\n", encoding="utf-8", newline="\n")
    (plugin / "settings.json").write_text("{not json", encoding="utf-8", newline="\n")
    (plugin / "hooks.toml").write_text(
        '[[hooks]]\non = "post_tool"\ntool = "bash"\n\n[[hooks]]\non = "sideways"\n', encoding="utf-8", newline="\n"
    )
    errs = "\n".join(Plugin.load(plugin).lint())
    for needle in (
        "frontmatter name is 'other'",
        "no description",
        "settings.json: not valid JSON",
        "post_tool hook needs a script",
        "'on' must be one of",
        "no stop hook",
    ):
        assert needle in errs, needle


def test_roles_are_checked_where_the_task_is_declared(plugin):
    with pytest.raises(PluginError, match="no role 'nobody'"):
        agent_task("x", plugin=plugin, role="nobody")
    (plugin / "agents" / "second.md").write_text("---\nname: second\ndescription: d\n---\n", encoding="utf-8", newline="\n")
    with pytest.raises(PluginError, match="name one"):
        agent_task("x", plugin=plugin)
    assert agent_task("x", plugin=plugin, role="second").role == "second"


def test_hooks_are_declared_once_and_rendered_into_each_agent(plugin):
    (plugin / "hooks" / "pre.sh").write_text("#!/usr/bin/env bash\nexit 0\n", encoding="utf-8", newline="\n")
    (plugin / "hooks" / "post.sh").write_text("#!/usr/bin/env bash\ncat >/dev/null\n", encoding="utf-8", newline="\n")
    add_hooks(
        plugin,
        '\n[[hooks]]\non = "pre_tool"\ntool = "bash"\nscript = "hooks/pre.sh"\n'
        '\n[[hooks]]\non = "post_tool"\ntool = "bash"\nmatch = "update-finding"\nscript = "hooks/post.sh"\n',
    )
    p = Plugin.load(plugin)
    assert any("out of date" in e for e in p.lint())  # declaration changed, renders did not
    written, notes = hooks.write(p)
    assert p.lint() == [] and hooks.stale(p) == []
    claude = json.loads((plugin / "hooks" / "hooks.json").read_text(encoding="utf-8"))["hooks"]
    assert claude["PreToolUse"][0]["matcher"] == "Bash"
    assert claude["PreToolUse"][0]["hooks"][0]["command"] == "${CLAUDE_PLUGIN_ROOT}/hooks/pre.sh"
    assert "Stop" in claude
    omp = (plugin / "omp" / "index.ts").read_text(encoding="utf-8")
    assert 'pi.on("tool_call"' in omp and 'pi.on("tool_result"' in omp and '"match": "update-finding"' in omp
    pi = (plugin / "pi" / "index.ts").read_text(encoding="utf-8")
    assert 'pi.on("tool_call"' in pi and "ExtensionAPI" in pi and "@oh-my-pi" not in pi and '"find": "Glob"' in pi
    # one package.json declares both extensions
    pkg = json.loads((plugin / "package.json").read_text(encoding="utf-8"))
    assert pkg["omp"] == {"extensions": ["./omp/index.ts"]} and pkg["pi"] == {"extensions": ["./pi/index.ts"]}
    assert any("stop hook cannot continue" in n for n in notes)  # the difference is stated, not hidden
    assert plugin_extension_args([str(plugin)]) == ["-e", str(plugin.resolve() / "omp" / "index.ts")]
    opencode = (plugin / "opencode" / "index.js").read_text(encoding="utf-8")
    assert '"tool.execute.before"' in opencode and '"tool.execute.after"' in opencode and '"match": "update-finding"' in opencode
    assert any(n.startswith("opencode: a stop hook") for n in notes)
    launch = Launch(prompt="x", plugin_dirs=(str(plugin),))
    assert OpencodeBackend(base_env={}).config(launch)["plugin"] == [(plugin.resolve() / "opencode" / "index.js").as_uri()]
    assert pi_plugin_args([str(plugin)])[-2:] == ["-e", str(plugin / "pi" / "index.ts")]


def test_the_template_names_every_agent_and_file_it_renders_for(plugin):
    from contraagent._internal.backends import backend_class, known_agents
    from contraagent._internal.plugins.scaffold import rendered_comment

    p = Plugin.load(plugin)
    for agent, (files, _) in hooks.RENDERED_FILES.items():  # what each renderer says it writes
        assert set(hooks.render(p, [agent])[0]) <= {*files, "settings.json"}
    (plugin / "hooks" / "pre.sh").write_text("#!/usr/bin/env bash\nexit 0\n", encoding="utf-8", newline="\n")
    add_hooks(plugin, '\n[[hooks]]\non = "pre_tool"\ntool = "bash"\nscript = "hooks/pre.sh"\n')
    p = Plugin.load(plugin)
    for agent, (files, tool_files) in hooks.RENDERED_FILES.items():
        assert set(hooks.render(p, [agent])[0]) == {*files, *tool_files}
    toml = (plugin / "hooks.toml").read_text(encoding="utf-8")
    assert toml.startswith(rendered_comment() + "\n")
    for agent, (files, tool_files) in hooks.RENDERED_FILES.items():
        assert f"#   {agent} " in toml and all(f in toml for f in (*files, *tool_files))
    readme = (plugin / "README.md").read_text(encoding="utf-8")
    for agent in known_agents():
        assert f"`{backend_class(agent).binary}`" in readme
    examples = Path(__file__).parents[1] / "src/contraagent/docs/examples"
    for copy in (examples / "demo/plugins/docs", examples / "tutorial/plugins/triage"):  # the template's copies
        assert (copy / "hooks.toml").read_text(encoding="utf-8").startswith(rendered_comment() + "\n")
        assert readme.splitlines()[2] in (copy / "README.md").read_text(encoding="utf-8")


def test_a_new_agent_registers_its_own_renderer(plugin, monkeypatch):
    # The registration goes into copies: the other tests see the agents as they are.
    monkeypatch.setattr(hooks, "RENDERERS", dict(hooks.RENDERERS))
    monkeypatch.setattr(hooks, "RENDERED_FILES", dict(hooks.RENDERED_FILES))
    hooks.register_renderer("fake", lambda p: ({"fake.txt": ",".join(h["on"] for h in p.hooks)}, []))
    files, _ = hooks.render(Plugin.load(plugin), ["fake"])
    assert files == {"fake.txt": "stop"}


def test_a_coding_agent_without_a_named_agent_flag_gets_the_role_attached(plugin, tmp_path):
    class Inline:  # omp: no --agent, so the role's definition travels as a file
        needs_inline_role_file = True

    class Native:  # Claude Code: --agent resolves the role itself
        needs_inline_role_file = False

    task_spec = agent_task("summarize", plugin=plugin)
    graph = Graph(tmp_path / "out")
    with graph.building():
        task_spec("a")
    [task] = graph.tasks()
    adapter = SpecAdapter("r", tmp_path)
    assert adapter.context_files(task, Inline()) == (str(plugin.resolve() / "agents" / "worker.md"),)
    assert adapter.context_files(task, Native()) == ()


def test_cli(plugin, tmp_path):
    def run(*a):
        return subprocess.run([sys.executable, "-m", "contraagent", *a], capture_output=True, text=True, cwd=tmp_path, encoding="utf-8")

    ok = run("plugin", "lint", str(plugin.parent))
    assert ok.returncode == 0 and "✓" in ok.stdout
    (plugin / "agents" / "worker.md").unlink()
    bad = run("plugin", "lint", str(plugin))
    assert bad.returncode == 1 and "no role" in bad.stdout
    assert "refusing" in run("plugin", "new", str(plugin)).stderr
    assert run("call", "validate").returncode == 0  # no call file: nothing to check


def skill_plugin(root, name="common", skill="house-style"):
    (root / ".claude-plugin").mkdir(parents=True)
    (root / ".claude-plugin" / "plugin.json").write_text(json.dumps({"name": name}), encoding="utf-8", newline="\n")
    (root / "skills" / skill).mkdir(parents=True)
    (root / "skills" / skill / "SKILL.md").write_text(
        f"---\nname: {skill}\ndescription: d\n---\nShort sentences.\n", encoding="utf-8", newline="\n"
    )
    return root


def test_a_skill_plugin_is_loaded_after_the_tasks_own(plugin, tmp_path):
    common = skill_plugin(tmp_path / "plugins" / "common")
    spec = agent_task("summarize", plugin=plugin, skills_from=[common])
    graph = Graph(tmp_path / "out")
    with graph.building():
        spec("a")
    [task] = graph.tasks()
    adapter = SpecAdapter("r", tmp_path)
    assert adapter.plugin_dirs(task) == (str(plugin.resolve()), str(common.resolve()))
    assert adapter.settings_path(task) == str(plugin.resolve() / "settings.json")  # the task's own plugin's only
    assert adapter.mcp_config_path(task) is None
    definition = adapter.definition(task)
    assert definition["plugin_dirs"] == [plugin.resolve().as_posix(), common.resolve().as_posix()]
    assert {"path": "common/skills/house-style/SKILL.md", "part": "skill"}.items() <= next(
        f for f in definition["files"] if f["path"].startswith("common/")
    ).items()


def test_a_skill_plugin_holds_skills_only(plugin, tmp_path):
    common = skill_plugin(tmp_path / "common")
    assert Plugin.load(common).skills_only and Plugin.load(common).lint() == []  # no role, no stop hook: not asked for
    (common / "settings.json").write_text("{}", encoding="utf-8", newline="\n")
    (common / "agents").mkdir()
    with pytest.raises(PluginError, match=r"holds agents, settings.json; a plugin it names holds skills only"):
        agent_task("summarize", plugin=plugin, skills_from=[common])
    with pytest.raises(PluginError, match="hooks.toml, hooks, package.json, agy, codex, omp;"):  # a task's own plugin is not a skill plugin
        agent_task("summarize", plugin=plugin, skills_from=[plugin])


def test_skills_from_is_relative_to_the_declaring_file_and_part_of_the_fingerprint(plugin, tmp_path):
    common = skill_plugin(tmp_path / "plugins" / "common")
    declaring = tmp_path / "tasks.py"
    declaring.write_text(
        "from contraagent import agent_task\nspec = agent_task('summarize', plugin='plugins/summarize', skills_from=['plugins/common'])\n",
        encoding="utf-8",
        newline="\n",
    )
    declared = runpy.run_path(str(declaring))["spec"]
    assert [p.root for p in declared.plugins] == [plugin.resolve(), common.resolve()]
    a = agent_task("summarize", plugin=plugin, skills_from=[common])
    assert a.differences(agent_task("summarize", plugin=plugin)) == ["skills", "skills_from"]
    digest = a.digest()
    (common / "skills" / "house-style" / "SKILL.md").write_text(
        "---\nname: house-style\ndescription: d\n---\nLong sentences.\n", encoding="utf-8", newline="\n"
    )
    assert a.digest() != digest  # an edited skill runs the task again on resume


def test_check_lints_every_plugin_a_task_loads(plugin, tmp_path):
    from contraagent import Pipeline
    from contraagent.testing import StubAgent

    common = skill_plugin(tmp_path / "common")
    spec = agent_task("summarize", plugin=plugin, skills_from=[common], table={"max_turns": 1, "timeout_s": 10})
    (common / "skills" / "house-style" / "SKILL.md").write_text("no frontmatter\n", encoding="utf-8", newline="\n")
    report = Pipeline(backends=StubAgent().backends()).check(lambda: spec("a"))
    assert any(str(common.resolve()) in e and "frontmatter has no name" in e for e in report.errors)


def test_the_example_shares_one_skill_plugin(tmp_path):
    from contraagent import Pipeline
    from contraagent.docs.examples.skills import tasks
    from contraagent.testing import StubAgent

    agent = StubAgent({"summarize": lambda launch: {"unit": launch.unit, "points": ["a"]}, "write_note": "# Note\n"})
    report = Pipeline(runs_dir=tmp_path / "runs", backends=agent.backends(), cwd=tmp_path).run(tasks.notes, units=["alpha"])
    assert report.ok
    style = str(Path(tasks.__file__).parent / "plugins" / "house-style")
    # Its skills plugin comes after the task's own, and before contraagent's notice hooks.
    assert {launch.kind: launch.launch.plugin_dirs[-2] for launch in agent.launches} == {"summarize": style, "write_note": style}
    assert {launch.role for launch in agent.launches} == {"summarizer", "writer"}


def test_a_skill_linked_in_from_elsewhere_is_the_plugin_s(plugin, tmp_path):
    """A skill directory that is a symbolic link is read like any other: its files are in
    the digest and the definition, and a link back up the tree is read once."""
    elsewhere = tmp_path / "shared" / "s1"
    (elsewhere / "refs").mkdir(parents=True)
    (elsewhere / "SKILL.md").write_text("---\nname: s1\ndescription: d\n---\nShort sentences.\n", encoding="utf-8", newline="\n")
    (elsewhere / "refs" / "terms.md").write_text("terms\n", encoding="utf-8", newline="\n")
    (plugin / "skills" / "s1").symlink_to(elsewhere, target_is_directory=True)
    (elsewhere / "loop").symlink_to(plugin / "skills", target_is_directory=True)  # a cycle
    p = Plugin.load(plugin)
    paths = [path for path, _ in p.skill_files()]
    assert "skills/s1/SKILL.md" in paths and "skills/s1/refs/terms.md" in paths
    assert len(paths) == len(set(paths))
    assert "skills/s1/SKILL.md" in [f["path"] for f in p.definition("worker")["files"]]
    a = agent_task("summarize", plugin=plugin)
    digest = a.digest()
    (elsewhere / "SKILL.md").write_text("---\nname: s1\ndescription: d\n---\nLong sentences.\n", encoding="utf-8", newline="\n")
    assert a.digest() != digest  # editing the linked skill runs the task again on resume


def test_render_leaves_a_skill_plugin_alone_and_lint_names_what_it_left(tmp_path, capsys):
    from contraagent._internal.cli import main

    common = skill_plugin(tmp_path / "common")
    assert main(["plugin", "render", str(common)]) == 0
    assert "is a skill plugin: it declares no hooks, so nothing is rendered" in capsys.readouterr().out
    assert sorted(p.name for p in common.iterdir()) == [".claude-plugin", "skills"]
    assert Plugin.load(common).lint() == []
    # what an older render left behind
    (common / "package.json").write_text('{"name": "common", "version": "0.1.0"}\n', encoding="utf-8", newline="\n")
    (common / "hooks").mkdir()
    (common / "hooks" / "hooks.json").write_text('{"hooks": {}}\n', encoding="utf-8", newline="\n")
    errs = Plugin.load(common).lint()
    assert errs == ["hooks, package.json: written by `contraagent plugin render`, which a skill plugin does not need; remove them"]
    with pytest.raises(PluginError, match="written by `contraagent plugin render`; remove them"):
        agent_task("t", instructions="x", skills_from=[common])


DRIVE = """
const [, , root] = process.argv;
const out = {};
const write = { path: `${root}/n.md`, content: "x" };
const oc = await (await import(`${root}/opencode/index.js`)).ContraagentHooks({ directory: root });
const result = { title: "edit", output: "Edited.", metadata: {} };
await oc["tool.execute.after"]({ tool: "edit", args: { filePath: write.path, oldString: "a", newString: "b" } }, result);
out.opencode = result.output;
for (const agent of ["omp", "pi"]) {
  const handlers = {};
  (await import(`${root}/${agent}/index.ts`)).default({ on: (name, fn) => (handlers[name] = fn) });
  const input = agent === "pi"
    ? { path: write.path, edits: [{ oldText: "a", newText: "b" }] }
    : { path: write.path, old_string: "a", new_string: "b" };
  const r = await handlers.tool_result({ toolName: "edit", input, content: [{ type: "text", text: "Edited." }] }, { cwd: root });
  out[agent] = r.content.map((c) => c.text).join(" | ");
  out[`${agent}_unnamed`] = await handlers.tool_result({ toolName: "read", input: { path: "x" }, content: [] }, { cwd: root }) ?? null;
}
console.log(JSON.stringify(out));
"""


@pytest.mark.skipif(shutil.which("bun") is None, reason="bun runs the rendered omp and pi extensions")
def test_each_agent_s_hooks_read_claude_code_s_input_and_return_a_post_tool_objection(plugin, tmp_path):
    """The rendered omp and pi extensions and the opencode plugin, driven as each agent calls
    them: the script reads `file_path`, `old_string` and `new_string` whatever the agent named
    them, and its exit 2 reaches the result the agent sees."""
    (plugin / "hooks" / "object.sh").write_text(
        '#!/usr/bin/env bash\ncat >> "$CLAUDE_PLUGIN_ROOT/seen.jsonl"\necho >> "$CLAUDE_PLUGIN_ROOT/seen.jsonl"\n'
        'echo "add a title line" >&2\nexit 2\n',
        encoding="utf-8",
        newline="\n",
    )
    (plugin / "hooks" / "object.sh").chmod(0o755)
    add_hooks(plugin, '\n[[hooks]]\non = "post_tool"\ntool = "edit"\nscript = "hooks/object.sh"\n')
    hooks.write(Plugin.load(plugin))
    (tmp_path / "drive.mjs").write_text(DRIVE, encoding="utf-8", newline="\n")
    proc = subprocess.run(
        ["bun", str(tmp_path / "drive.mjs"), str(plugin.resolve())], capture_output=True, text=True, timeout=60, encoding="utf-8"
    )
    assert proc.returncode == 0, proc.stderr
    out = json.loads(proc.stdout)
    said = hooks.FEEDBACK.replace("\\n", "\n") + "add a title line"  # the JS template literal reads `\\n` as a line break
    assert out["opencode"] == f"Edited.\n\n{said}"
    assert out["omp"] == out["pi"] == f"Edited. | {said}"
    assert out["omp_unnamed"] is None and out["pi_unnamed"] is None  # a tool the hook does not name: unchanged
    seen = [json.loads(line) for line in (plugin / "seen.jsonl").read_text(encoding="utf-8").splitlines() if line.strip()]
    assert [s["tool_name"] for s in seen] == ["Edit"] * 3
    for s in seen:
        assert s["tool_input"]["file_path"].endswith("/n.md")
        assert (s["tool_input"]["old_string"], s["tool_input"]["new_string"]) == ("a", "b")


DRIVE_PATHS = """
const [, , root, cwd] = process.argv;
const paths = ["notes/n.md", "./notes/../notes/m.md", "~/x.md", `${cwd}/abs.md`];
const oc = await (await import(`${root}/opencode/index.js`)).ContraagentHooks({ directory: cwd });
for (const p of paths) {
  await oc["tool.execute.before"]({ tool: "write" }, { args: { filePath: p, content: "x" } });
  await oc["tool.execute.after"]({ tool: "write", args: { filePath: p, content: "x" } }, { output: "" });
}
for (const agent of ["omp", "pi"]) {
  const handlers = {};
  (await import(`${root}/${agent}/index.ts`)).default({ on: (name, fn) => (handlers[name] = fn) });
  for (const p of paths) {
    await handlers.tool_call({ toolName: "write", input: { path: p, content: "x" } }, { cwd });
    await handlers.tool_result({ toolName: "write", input: { path: p, content: "x" }, content: [] }, { cwd });
  }
}
"""


@pytest.mark.skipif(shutil.which("bun") is None, reason="bun runs the rendered omp and pi extensions")
def test_each_agent_s_hooks_read_an_absolute_file_path_as_claude_code_passes_it(plugin, tmp_path):
    """omp, pi and opencode pass on the path the model wrote, often relative to the session's
    directory; Claude Code always passes an absolute one, so a script matching `*/notes/*` or
    reading the file from another directory works on every agent."""
    (plugin / "hooks" / "seen.sh").write_text(
        '#!/usr/bin/env bash\ncat >> "$CLAUDE_PLUGIN_ROOT/seen.jsonl"\necho >> "$CLAUDE_PLUGIN_ROOT/seen.jsonl"\n',
        encoding="utf-8",
        newline="\n",
    )
    (plugin / "hooks" / "seen.sh").chmod(0o755)
    add_hooks(plugin, "".join(f'\n[[hooks]]\non = "{on}"\ntool = "write"\nscript = "hooks/seen.sh"\n' for on in ("pre_tool", "post_tool")))
    hooks.write(Plugin.load(plugin))
    cwd = tmp_path / "work"
    cwd.mkdir()
    (tmp_path / "drive.mjs").write_text(DRIVE_PATHS, encoding="utf-8", newline="\n")
    proc = subprocess.run(
        ["bun", str(tmp_path / "drive.mjs"), str(plugin.resolve()), str(cwd)], capture_output=True, text=True, timeout=60, encoding="utf-8"
    )
    assert proc.returncode == 0, proc.stderr
    seen = [
        json.loads(line)["tool_input"]["file_path"]
        for line in (plugin / "seen.jsonl").read_text(encoding="utf-8").splitlines()
        if line.strip()
    ]
    want = [str(cwd / "notes" / "n.md"), str(cwd / "notes" / "m.md"), str(Path.home() / "x.md"), str(cwd / "abs.md")]
    assert seen == [p for p in want for _ in ("pre", "post")] * 3  # opencode, omp, pi


#: A patch in Codex's `apply_patch` form, which opencode's `apply_patch` and omp's edit mode of
#: that name take too: a file added, one updated in one hunk, one moved and updated in two, one deleted.
PATCH = """*** Begin Patch
*** Add File: notes/a.md
+green tea
+
*** Update File: notes/b.md
@@
 # Title
-old line
+new line
*** Update File: c.md
*** Move to: moved/c.md
@@ one
-x
+y
@@ two
-p
+q
*** Delete File: gone.md
*** End Patch"""

# Logs what it read; objects to a file under notes/ but a.md.
OBJECT_TO_NOTES = """#!/usr/bin/env bash
input=$(cat)
echo "$input" >> "$CLAUDE_PLUGIN_ROOT/seen.jsonl"
case "$input" in *'/notes/a.md"'*) exit 0 ;; *'/notes/'*) echo "add a title" >&2; exit 2 ;; esac
"""


def seen_calls(plugin: Path) -> list[tuple[str, dict]]:
    path = plugin / "seen.jsonl"
    lines = path.read_text(encoding="utf-8").splitlines() if path.exists() else []
    return [(s["tool_name"], s["tool_input"]) for s in map(json.loads, filter(str.strip, lines))]


def objecting_plugin(plugin: Path, events=("pre_tool", "post_tool")) -> None:
    script = plugin / "hooks" / "object.sh"
    script.write_text(OBJECT_TO_NOTES, encoding="utf-8", newline="\n")
    script.chmod(0o755)
    declared = (f'\n[[hooks]]\non = "{on}"\ntool = "{t}"\nscript = "hooks/object.sh"\n' for on in events for t in ("write", "edit"))
    add_hooks(plugin, "".join(declared))
    hooks.write(Plugin.load(plugin))


DRIVE_OPENCODE_PATCH = """
const [, , root, cwd, patch] = process.argv;
const oc = await (await import(`${root}/opencode/index.js`)).ContraagentHooks({ directory: cwd });
const out = {};
try {
  await oc["tool.execute.before"]({ tool: "apply_patch" }, { args: { patchText: patch } });
} catch (e) {
  out.blocked = e.message;
}
const result = { output: "Success." };
await oc["tool.execute.after"]({ tool: "apply_patch", args: { patchText: patch } }, result);
out.output = result.output;
console.log(JSON.stringify(out));
"""


@pytest.mark.skipif(shutil.which("bun") is None, reason="bun runs the rendered opencode plugin")
def test_opencode_s_apply_patch_reaches_a_script_as_write_and_edit_per_file(plugin, tmp_path):
    """opencode gives GPT models `apply_patch` in place of `write` and `edit`: a `write` or `edit`
    hook runs once for each file the patch adds or updates, with the input Codex's bridge gives
    (`patch_inputs`), and its objection blocks the call or reaches the tool's output."""
    objecting_plugin(plugin)
    cwd = tmp_path / "work"
    cwd.mkdir()
    (tmp_path / "drive.mjs").write_text(DRIVE_OPENCODE_PATCH, encoding="utf-8", newline="\n")
    argv = ["bun", str(tmp_path / "drive.mjs"), str(plugin.resolve()), str(cwd), PATCH]
    proc = subprocess.run(argv, capture_output=True, text=True, timeout=60, encoding="utf-8")
    assert proc.returncode == 0, proc.stderr
    out = json.loads(proc.stdout)
    calls = hooks.patch_inputs(PATCH, str(cwd))
    assert [name for name, _ in calls] == ["Write", "Edit", "Edit"]  # a.md added, b.md and c.md updated, gone.md deleted
    assert seen_calls(plugin) == calls[:2] + calls  # before the call: up to b.md, which objects; after it: every file
    assert out["blocked"] == "add a title"
    assert out["output"] == "Success.\n\n" + hooks.FEEDBACK.replace("\\n", "\n") + "add a title"


DRIVE_OMP_EDIT = """
const [, , root, cwd, inputs] = process.argv;
const handlers = {};
(await import(`${root}/omp/index.ts`)).default({ on: (name, fn) => (handlers[name] = fn) });
const out = [];
for (const input of JSON.parse(inputs)) {
  const blocked = (await handlers.tool_call?.({ toolName: "edit", input }, { cwd })) ?? null;
  const result = await handlers.tool_result?.({ toolName: "edit", input, content: [{ type: "text", text: "Edited." }] }, { cwd });
  out.push({ blocked, said: result ? result.content.map((c) => c.text).slice(1) : [] });
}
console.log(JSON.stringify(out));
"""


def drive_omp_edits(plugin: Path, tmp_path: Path, edits: list[str | dict]) -> tuple[Path, list[dict]]:
    """What the rendered omp extension makes of each of `edits`, omp's `edit` calls: a text is the
    `input` of the edit modes that give it one, a dict the arguments themselves."""
    cwd = tmp_path / "work"
    cwd.mkdir(exist_ok=True)
    (tmp_path / "drive.mjs").write_text(DRIVE_OMP_EDIT, encoding="utf-8", newline="\n")
    inputs = [{"input": e} if isinstance(e, str) else e for e in edits]
    argv = ["bun", str(tmp_path / "drive.mjs"), str(plugin.resolve()), str(cwd), json.dumps(inputs)]
    proc = subprocess.run(argv, capture_output=True, text=True, timeout=60, encoding="utf-8")
    assert proc.returncode == 0, proc.stderr
    return cwd, json.loads(proc.stdout)


@pytest.mark.skipif(shutil.which("bun") is None, reason="bun runs the rendered omp extension")
def test_an_omp_edit_of_one_text_reaches_a_script_once_per_file_it_names(plugin, tmp_path):
    """omp's edit modes but `replace` and `patch` give its `edit` one `input` text (omp 19.6's
    `sloppy` by default): a hook reads Claude Code's `Edit` of each file the text names, with
    `old_string` and `new_string` when the file's change is one."""
    objecting_plugin(plugin, events=("post_tool",))
    texts = {
        "sloppy": "@@:open s.md\n@@:find\nold\n@@:rep\nnew\n",
        "sloppy, several files": (
            '@@:begin\n@@:open a.txt\n@@:find\nx\n@@:repn\ny\n@@:open "b c.txt"\n@@:find\nq\n@@:after\nr\n'
            "@@:find\nz\n@@:before\nw\n@@:open a.txt all\n@@:find\nk\n@@:rep\nl\n@@:end\n@@:open after-the-end.txt\n"
        ),
        "sloppy, an insertion": "@@:open i.py\n@@:find\ndef f():\n@@:after\n    pass",
        "sloppy, escaped headers": "@@:open e.md\n@@:find\n\\@@:find\n@@:rep\n\\\\@@:rep\n",
        "hashline": "*** Begin Patch\n[h.py#12AB]\nPUT 1.=1:\n+[x]\n[gone.py#00FF]\nREM\n[c.py#0000]\nMV d.py\n*** End Patch\n",
        "apply_patch": PATCH,
        "magic": "# m.py\nrename bar to baz\n```\n# not a file\n```\n",
        "words": "In foo.py, rename bar to baz.",
    }
    cwd, out = drive_omp_edits(plugin, tmp_path, list(texts.values()))
    file = {name: str(cwd / name) for name in ("s.md", "a.txt", "b c.txt", "i.py", "e.md", "h.py", "d.py", "m.py")}
    assert seen_calls(plugin) == [
        ("Edit", {"file_path": file["s.md"], "old_string": "old", "new_string": "new"}),
        ("Edit", {"file_path": file["a.txt"], "old_string": "x", "new_string": "y", "replace_all": True}),
        ("Edit", {"file_path": file["b c.txt"]}),  # two changes: no single old and new string
        ("Edit", {"file_path": file["i.py"], "old_string": "def f():", "new_string": "def f():\n    pass"}),
        ("Edit", {"file_path": file["e.md"], "old_string": "@@:find", "new_string": "\\@@:rep"}),
        ("Edit", {"file_path": file["h.py"]}),
        ("Edit", {"file_path": file["d.py"]}),  # c.py moved there; gone.py removed
        *hooks.patch_inputs(PATCH, str(cwd)),
        ("Edit", {"file_path": file["m.py"]}),
        ("Edit", {"input": "In foo.py, rename bar to baz."}),  # no file named: as omp gave it
    ]
    said = hooks.FEEDBACK.replace("\\n", "\n") + "add a title"
    assert [o["said"] for o in out] == [[]] * 5 + [[said]] + [[]] * 2  # notes/b.md of the patch
    assert all(o["blocked"] is None for o in out)


@pytest.mark.skipif(shutil.which("bun") is None, reason="bun runs the rendered omp extension")
def test_a_pre_tool_hook_blocks_an_omp_edit_for_one_file_of_its_text(plugin, tmp_path):
    objecting_plugin(plugin, events=("pre_tool",))
    text = "@@:open notes/a.md\n@@:find\na\n@@:rep\nb\n@@:open notes/b.md\n@@:find\na\n@@:rep\nb\n@@:open c.md\n@@:find\na\n@@:rep\nb"
    cwd, [out] = drive_omp_edits(plugin, tmp_path, [text])
    assert out["blocked"] == {"block": True, "reason": "add a title"}
    assert [Path(i["file_path"]).relative_to(cwd).as_posix() for _, i in seen_calls(plugin)] == ["notes/a.md", "notes/b.md"]


@pytest.mark.skipif(shutil.which("bun") is None, reason="bun runs the rendered omp extension")
def test_an_omp_edit_of_the_patch_mode_reaches_a_script_as_write_or_edit(plugin, tmp_path):
    """omp's `patch` mode gives its `edit` a `path` and `edits` that change that one file (omp
    19.6's schema and `editDescription` of the mode): a hook reads Claude Code's `Write` of a file
    it creates, and `Edit` of one it changes, at the path it moves the file to, with `old_string`
    and `new_string` when the change is one hunk; a file it deletes reaches no script."""
    objecting_plugin(plugin, events=("pre_tool", "post_tool"))
    edits = {
        "a creation": {"path": "n.txt", "edits": [{"op": "create", "diff": "Hello\n"}]},
        "an update": {"path": "app.py", "edits": [{"op": "update", "diff": "@@ def greet():\n def greet():\n-  hi()\n+  hello()\n"}]},
        "an update with no op or header": {"path": "app.py", "edits": [{"diff": "-a\n+b\n"}]},
        "two hunks": {"path": "two.py", "edits": [{"op": "update", "diff": "@@ one\n-a\n+b\n"}, {"diff": "@@ two\n-c\n+d\n"}]},
        "a move": {"path": "old.py", "edits": [{"op": "update", "rename": "new.py", "diff": "@@\n-a\n+b\n"}]},
        "a move alone": {"path": "old.py", "edits": [{"rename": "moved.py"}]},
        "a deletion": {"path": "gone.md", "edits": [{"op": "delete"}]},
        "a creation and more": {"path": "made.md", "edits": [{"op": "create", "diff": "x\n"}, {"op": "update", "diff": "@@\n-x\n+y\n"}]},
        "an update under notes/": {"path": "notes/b.md", "edits": [{"op": "update", "diff": "@@\n # Title\n-old\n+new\n"}]},
    }
    cwd, out = drive_omp_edits(plugin, tmp_path, list(edits.values()))
    file = {name: str(cwd / name) for name in ("n.txt", "app.py", "two.py", "new.py", "moved.py", "made.md", "notes/b.md")}
    calls = [
        ("Write", {"file_path": file["n.txt"], "content": "Hello\n"}),
        ("Edit", {"file_path": file["app.py"], "old_string": "def greet():\n  hi()", "new_string": "def greet():\n  hello()"}),
        ("Edit", {"file_path": file["app.py"], "old_string": "a", "new_string": "b"}),
        ("Edit", {"file_path": file["two.py"]}),  # two changes: no single old and new string
        ("Edit", {"file_path": file["new.py"], "old_string": "a", "new_string": "b"}),
        ("Edit", {"file_path": file["moved.py"]}),
        ("Write", {"file_path": file["made.md"]}),  # its text is the creation's and the update's together
        ("Edit", {"file_path": file["notes/b.md"], "old_string": "# Title\nold", "new_string": "# Title\nnew"}),
    ]
    assert seen_calls(plugin) == [c for call in calls for c in (call, call)]  # each before the call and after it
    said = hooks.FEEDBACK.replace("\\n", "\n") + "add a title"
    assert [o["blocked"] for o in out] == [None] * 8 + [{"block": True, "reason": "add a title"}]
    assert [o["said"] for o in out] == [[]] * 8 + [[said]]
