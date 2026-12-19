"""Claude Code backend: `claude -p` with stream-json output.

Each launch can load one static plugin dir (`--plugin-dir`), so the
invocation sees exactly one agent, its skill bundle, its command prompt,
and its settings — never the working tree's top-level .claude/ directory.

It holds the argv surface and the credentials; the stream reader is `wire.py`,
the account of a login `login.py`. Env isolation (PARENT_SESSION_ENV + DEFAULT_ENV) and the
provider identity (`Credential`) are shared with the omp backend.
Plugin isolation rides on top: `--plugin-dir`, with `--agent` naming the
task's role in that plugin.
"""

from __future__ import annotations

import json
import re
import shutil
from pathlib import Path
from types import ModuleType

from contraagent._internal.backends.base import PARENT_SESSION_ENV, Backend, ResumeById, installed, url_names
from contraagent._internal.backends.claude import wire as claude_wire
from contraagent._internal.backends.claude.login import CREDENTIALS, login_account, read_credentials, subscription_login
from contraagent._internal.backends.credentials import (
    Ambient,
    ApiKey,
    Bedrock,
    Credential,
    CredentialBinding,
    CredentialError,
    Gateway,
    OAuthToken,
    Subscription,
    Vertex,
    WorkloadIdentity,
    child_env,
    secret_value,
)
from contraagent._internal.backends.launch import (
    ACCOUNT_SECRET,
    Launch,
    LaunchResult,
    Login,
    Needs,
    account_digest,
    readable_roots,
    writable_out,
)
from contraagent._internal.backends.logins import LoginFile
from contraagent._internal.backends.process import confined_state, via_stdin
from contraagent._internal.backends.refusal import Signals
from contraagent._internal.backends.wire import EventFold

# Env added to every child: no CLAUDE.md files, no auto-memory (its index in the
# prompt, its writes). A task agent's instructions are its plugin and its call
# file. Confirmed present in CLI binaries >= 2.1.240; on older builds the reads
# silently resume and nothing breaks.
DEFAULT_ENV = {"CLAUDE_CODE_DISABLE_CLAUDE_MDS": "1", "CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1"}
# The settings files a launch reads when it names none: none. The user's, the
# project's and the local ones bring hooks, skills, commands, agents, plugins and
# permissions of their own; a task agent gets its plugin's (`--plugin-dir`, its
# settings.json through `--settings`). Built-in tools and skills are unaffected.
DEFAULT_SETTING_SOURCES = ""

#: The directories of Claude Code's config directory that hold the user's add-ons, which a
#: confined launch whose kind asks for them reads through links of its state directory.
ADD_ON_DIRS = ("skills", "agents", "commands")
#: The files of Claude Code's config directory that hold its secrets: its /login, its settings
#: (hooks, permissions, MCP servers, variables) and its state (`.claude.json`).
SECRETS = (CREDENTIALS, "settings.json", "settings.local.json", ".claude.json")


def installed_plugins(config: Path) -> tuple[str, ...]:
    """The plugins installed for the user in the config directory `config` (`claude plugin
    install`, `plugins/installed_plugins.json`) that its settings enable (`enabledPlugins`):
    the directory of each."""
    try:
        found = json.loads((config / "plugins" / "installed_plugins.json").read_text(encoding="utf-8")).get("plugins", {})
        enabled = json.loads((config / "settings.json").read_text(encoding="utf-8")).get("enabledPlugins", {})
    except (OSError, ValueError, AttributeError):
        return ()
    out = [
        entry["installPath"]
        for name, entries in (found.items() if isinstance(found, dict) else ())
        if isinstance(enabled, dict) and enabled.get(name) is True
        for entry in (entries if isinstance(entries, list) else ())
        if isinstance(entry, dict) and entry.get("scope") == "user" and isinstance(entry.get("installPath"), str)
    ]
    return tuple(dict.fromkeys(out))


# Env a confined launch adds (contraagent docs workers): no traffic but the model's (no
# telemetry, error reports or feature flags), no update of its install, and its temporary
# files in the confinement's own /tmp.
CONFINED_ENV = {"CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "DISABLE_AUTOUPDATER": "1", "CLAUDE_CODE_TMPDIR": "/tmp"}
# The name of Anthropic's API: the model's, for an API key and a long-lived OAuth token alike.
ANTHROPIC_API = "api.anthropic.com"
# The names a /login uses besides the API: its tokens are refreshed at `platform.claude.com`
# (`/v1/oauth/token`), and `claude.ai` serves its sign-in (code.claude.com/docs/en/network-config).
LOGIN_NAMES = ("platform.claude.com", "claude.ai")

# First CLI version supporting `--permission-prompts`. Older CLIs die on
# unknown flags, so the flag is withheld when the version is unknown.
PERMISSION_PROMPTS_MIN = (2, 1, 259)

# Claude session ids are UUIDs. Anything else is refused before it is
# joined into a path: the id comes from the child's own stream, and a
# deletion keyed on it must not be steerable outside the session store.
_SESSION_ID_RE = re.compile(r"^[0-9A-Za-z][0-9A-Za-z-]{0,63}$")


#: Claude Code's model aliases (its documentation, "Model configuration"), each with the
#: variables that may point it at another model; '' is no model, Claude Code's default.
_ALIASES: dict[str, tuple[str, ...]] = {
    "": ("ANTHROPIC_MODEL",),
    "default": (),
    "best": ("ANTHROPIC_DEFAULT_FABLE_MODEL", "ANTHROPIC_DEFAULT_OPUS_MODEL"),
    "fable": ("ANTHROPIC_DEFAULT_FABLE_MODEL",),
    "opus": ("ANTHROPIC_DEFAULT_OPUS_MODEL",),
    "sonnet": ("ANTHROPIC_DEFAULT_SONNET_MODEL",),
    "haiku": ("ANTHROPIC_DEFAULT_HAIKU_MODEL",),
    "opusplan": ("ANTHROPIC_DEFAULT_OPUS_MODEL", "ANTHROPIC_DEFAULT_SONNET_MODEL"),
}


class ClaudeBackend(ResumeById, Backend):
    """Headless Claude Code: `claude -p` with stream-json output.

    `Launch.system_prompt` and `Launch.append_system_prompt` reach it as files of the
    launch's scratch directory (`--system-prompt-file`, `--append-system-prompt-file`), and
    a prompt past `STDIN_THRESHOLD` (`via_stdin`) over stdin, so no text of the task makes its
    command line longer than the operating system takes."""

    name = "claude"
    stop_hooks_file: str | None = "hooks/hooks.json"
    binary = "claude"
    effort_levels: tuple[str, ...] | None = ("low", "medium", "high", "xhigh", "max")
    # `--fallback-model` takes a comma-separated list and tries each in
    # order when the default is overloaded. Verified on 2.1.285.
    native_model_chain = True
    drivable_model_chain = True
    # `--tools ""`, `--system-prompt`, and the `--setting-sources ""` and
    # `--strict-mcp-config` every launch already gets.
    light_launch = True
    wire: ModuleType | None = claude_wire
    signals: Signals = claude_wire.SIGNALS
    # `--max-turns` and `--max-budget-usd` are its own; one call's input is watched.
    watched_limits: frozenset[str] = frozenset({"context_budget"})

    @classmethod
    def tool_deny_problem(cls, denied: tuple[str, ...]) -> str | None:
        """Claude Code denies tools and their patterns itself (`--disallowedTools`)."""
        return None

    # A resumed session's `total_cost_usd` covers the session so far (measured on 2.1.296:
    # $0.00128, then $0.00212 for a second launch of one session).
    cost_is_session_total = True

    def __init__(self, binary: str = "claude", base_env: dict[str, str] | None = None):
        super().__init__(binary, base_env)

    #: The variables with which Claude Code bills a cloud provider, a gateway or an API key
    #: before a login (its precedence below): an `ambient` launch with one set is metered.
    _METERED_ENV = (
        "CLAUDE_CODE_USE_BEDROCK",
        "CLAUDE_CODE_USE_VERTEX",
        "CLAUDE_CODE_USE_FOUNDRY",
        "ANTHROPIC_BASE_URL",
        "ANTHROPIC_AUTH_TOKEN",
        "ANTHROPIC_API_KEY",
    )

    def metered(self, credential: Credential, model: str = "") -> bool:
        """A `subscription` (a /login) and an `oauth_token` (`claude setup-token`) are a Claude
        subscription's, flat-rate; any other credential is metered. `ambient` is what Claude
        Code picks, in its order: a cloud provider, a gateway or an API key in the environment
        (`_METERED_ENV`) is metered; else `CLAUDE_CODE_OAUTH_TOKEN`, or a /login of a
        subscription in its config directory (`subscription_login`), is flat-rate; else (no
        login, a Console login) metered. Claude Code reports a list-price cost on a
        subscription too (`modelUsage[<model>].costBasis` `list`): its list-price estimate."""
        if not isinstance(credential, Ambient):
            return super().metered(credential, model)
        env = self._base_env
        if any(env.get(k) for k in self._METERED_ENV):
            return True
        if env.get("CLAUDE_CODE_OAUTH_TOKEN"):
            return False
        return not subscription_login(env.get("CLAUDE_CONFIG_DIR"), env.get("HOME"))

    def zero_cost_problem(self, credential: Credential, model: str) -> str | None:
        """Claude Code prices a call from its own table of Claude's models, or from one a
        gateway gives it, and says which in its result (`modelUsage[<model>].costBasis`: `list`,
        a managed table, or `unknown` for a model neither table knows, whose cost it estimates
        at a price of its own). Only at the end of the launch, so a model whose name is not one
        of Claude's, `model` itself or the one an alias of Claude Code's points to here
        (`ANTHROPIC_DEFAULT_<ALIAS>_MODEL`, `ANTHROPIC_MODEL` for no model), is refused under a
        cap on a metered credential: neither its cost cap nor contraagent's can bound what it
        spends. A subscription runs Claude's models only, and costs 0."""
        name = model.removesuffix("[1m]")
        names = [self._base_env.get(v, "") for v in _ALIASES[name]] if name in _ALIASES else [name]
        unpriced = next((n for n in names if n and "claude" not in n.lower()), None)
        if unpriced is None:
            return None
        return (
            f"Claude Code's own price table has no price for model {unpriced}, which is not one of Claude's: "
            "the cost of its calls is not known (costBasis unknown) until the launch ends"
        )

    def fold(self, launch: Launch) -> EventFold:
        return claude_wire.StreamReader(launch.limits)

    def env(self, launch: Launch) -> dict[str, str]:
        """The child environment (`child_env`): the parent's minus the parent-session
        variables, claude's own defaults and `launch.env`; for any credential but
        `ambient`, with every other credential removed and the chosen one applied last."""
        binding = self.bind_credential(launch.credential, launch.model, env=self._base_env, label=launch.label)
        return child_env(
            self._base_env, launch.credential, binding, launch.env, drop=PARENT_SESSION_ENV, defaults={**DEFAULT_ENV, "AGMSG_SKIP": "1"}
        )

    # --- credentials -------------------------------------------------------
    #
    # Claude Code's own precedence, highest first (code.claude.com/docs/en/authentication):
    # cloud provider (CLAUDE_CODE_USE_*) > ANTHROPIC_AUTH_TOKEN > ANTHROPIC_API_KEY >
    # apiKeyHelper > CLAUDE_CODE_OAUTH_TOKEN > Anthropic profile / federation > /login.
    # Every one of those variables is removed first, so only the chosen one is set.
    # What remains ambient is file state: the /login credentials and settings in
    # CLAUDE_CONFIG_DIR, and Anthropic profiles in ANTHROPIC_CONFIG_DIR. Isolation
    # points both at empty directories: with no login there, a credential that does
    # not work fails ("Not logged in", checked against the real CLI) instead of
    # falling back to the subscription.

    def bind_credential(
        self, credential: Credential, model: str = "", *, env: dict[str, str] | None = None, label: str = ""
    ) -> CredentialBinding:
        c = credential
        if isinstance(c, Ambient):
            return CredentialBinding(isolation="ambient: the host's environment and Claude Code's own login")
        provider = getattr(c, "provider", "anthropic")
        if provider != "anthropic" and not isinstance(c, Gateway):  # a gateway speaks the Anthropic API to claude
            raise CredentialError(f"claude cannot use a {provider} {c.type} credential")

        match c:
            case Subscription():
                out = {"CLAUDE_CONFIG_DIR": str(c.config_dir)} if c.config_dir else {}
                if c.isolate:
                    out["ANTHROPIC_CONFIG_DIR"] = self._isolated_dir(label, "anthropic", create=env is not None)
                where = c.config_dir or "~/.claude"
                return CredentialBinding(out, isolated=c.isolate, isolation=f"the /login in {where}; no other credential variable set")
            case ApiKey():
                out = {"ANTHROPIC_API_KEY": secret_value(c.key, env)}
            case OAuthToken():
                out = {"CLAUDE_CODE_OAUTH_TOKEN": secret_value(c.token, env)}
            case Gateway():
                # Checked against the real CLI: requests go to <base_url>/v1/messages, the token as
                # `Authorization: Bearer` (ANTHROPIC_AUTH_TOKEN) or `x-api-key` (ANTHROPIC_API_KEY),
                # and ANTHROPIC_CUSTOM_HEADERS as extra headers.
                out = {"ANTHROPIC_BASE_URL": c.endpoint(env)}
                if c.token is not None:
                    out["ANTHROPIC_AUTH_TOKEN" if c.auth == "bearer" else "ANTHROPIC_API_KEY"] = secret_value(c.token, env)
                if c.headers:
                    out["ANTHROPIC_CUSTOM_HEADERS"] = c.header_lines()
            case WorkloadIdentity():
                out = {
                    "ANTHROPIC_FEDERATION_RULE_ID": c.federation_rule_id,
                    "ANTHROPIC_ORGANIZATION_ID": c.organization_id,
                    "ANTHROPIC_IDENTITY_TOKEN_FILE": str(c.identity_token_file),
                }
                if c.service_account_id:
                    out["ANTHROPIC_SERVICE_ACCOUNT_ID"] = c.service_account_id
                if c.workspace_id:
                    out["ANTHROPIC_WORKSPACE_ID"] = c.workspace_id
            case Bedrock():
                out = {"CLAUDE_CODE_USE_BEDROCK": "1", "AWS_REGION": c.region}
                if c.bearer is not None:
                    out["AWS_BEARER_TOKEN_BEDROCK"] = secret_value(c.bearer, env)
                elif c.aws_profile:
                    out["AWS_PROFILE"] = c.aws_profile
            case Vertex():
                out = {"CLAUDE_CODE_USE_VERTEX": "1", "ANTHROPIC_VERTEX_PROJECT_ID": c.project, "CLOUD_ML_REGION": c.region}
                if c.credentials_file:
                    out["GOOGLE_APPLICATION_CREDENTIALS"] = str(c.credentials_file)
            case _:
                raise CredentialError(f"claude cannot use {c.type} credentials")
        if c.isolate:
            out["CLAUDE_CONFIG_DIR"] = self._isolated_dir(label, "claude", create=env is not None)
            out["ANTHROPIC_CONFIG_DIR"] = self._isolated_dir(label, "anthropic", create=env is not None)
            return CredentialBinding(
                out, isolated=True, isolation="empty CLAUDE_CONFIG_DIR and ANTHROPIC_CONFIG_DIR: no stored login to fall back to"
            )
        return CredentialBinding(out, isolation="the user's config dirs stay visible")

    # --- confinement -------------------------------------------------------

    def confined(self, launch: Launch) -> Needs | None:
        """What Claude Code needs to run `launch` confined: its install (`~/.local/bin/claude` and
        the version it leads to, or an npm package and `node`), the `PATH` of their directories,
        its own defaults and `CONFINED_ENV`, and the names of its model's API:
        `api.anthropic.com` for an `api_key` or `oauth_token`, and with `LOGIN_NAMES` for a
        /login (`subscription`, and `ambient`, the worker's own), the `base_url`'s for a `gateway`
        (as this host reads an `env:` one), `bedrock-runtime.<region>.amazonaws.com` for
        `bedrock` with a bearer token, `<region>-aiplatform.googleapis.com` and
        `oauth2.googleapis.com` for `vertex` with a key file. Its state is the launch's state
        directory (`CLAUDE_CONFIG_DIR`), and its permission mode is the launch's, as on any
        host. A /login's `.credentials.json` (in its `config_dir`, else in the worker's
        `CLAUDE_CONFIG_DIR` or `~/.claude`) is copied there (`Needs.login`). Its secrets are that
        config directory's `.credentials.json`, its settings files and `.claude.json`, and
        `~/.claude.json`. Its add-ons, when the kind asks for them, are the config directory's
        `skills`, `agents` and `commands`, which `skills`, `agents` and `commands` of the state
        directory lead to, and the plugins installed for the user and enabled in its settings
        (`installed_plugins`), which the launch loads by `--plugin-dir`; its settings files stay
        unshown, so their hooks, permissions and MCP servers do not reach the launch. None for
        any other credential: an AWS profile or Google's own login lives in the worker's home,
        which no launch sees."""
        c = launch.credential
        names = self._confined_names(c)
        if names is None:
            return None
        found = installed(self.binary, self._base_env.get("PATH"))
        env = {**DEFAULT_ENV, "AGMSG_SKIP": "1", **CONFINED_ENV}
        config = self._config_dir(c)
        login = LoginFile(config / CREDENTIALS) if isinstance(c, (Subscription, Ambient)) else None
        home = Path(self._base_env.get("HOME") or str(Path.home()))
        secrets = (*(str(config / name) for name in SECRETS), str(home / ".claude.json"))
        if launch.confinement is None or not launch.confinement.add_ons:
            return Needs(install=found.paths, env=(*env.items(), *found.env()), names=names, login=login, secrets=secrets)
        kept = [d for d in ADD_ON_DIRS if (config / d).is_dir()]
        return Needs(
            install=found.paths,
            env=(*env.items(), *found.env()),
            names=names,
            login=login,
            secrets=secrets,
            add_ons=(*(str(config / d) for d in kept), *installed_plugins(config)),
            links=tuple((d, str(config / d)) for d in kept),
        )

    def _config_dir(self, c: Credential) -> Path:
        """The config directory of a /login: a subscription's `config_dir`, else the one this
        host's `CLAUDE_CONFIG_DIR` names, else `~/.claude`."""
        named = c.config_dir if isinstance(c, Subscription) else None
        home = self._base_env.get("HOME") or str(Path.home())
        return Path(named or self._base_env.get("CLAUDE_CONFIG_DIR") or Path(home) / ".claude").expanduser()

    def read_login(self, data: bytes) -> Login | None:
        """A `.credentials.json` (`read_credentials`): the `accountUuid` and `expiresAt` of its
        `claudeAiOauth`."""
        return read_credentials(data)

    def _confined_names(self, c: Credential) -> tuple[str, ...] | None:
        match c:
            case ApiKey() | OAuthToken() if c.provider == "anthropic":
                return (ANTHROPIC_API,)
            case Subscription() if c.provider == "anthropic":
                return (ANTHROPIC_API, *LOGIN_NAMES)
            case Ambient():
                return (ANTHROPIC_API, *LOGIN_NAMES)
            case Gateway():
                return url_names(lambda: c.endpoint(self._base_env))
            case Bedrock() if c.bearer is not None:
                return (f"bedrock-runtime.{c.region}.amazonaws.com",)
            case Vertex() if c.credentials_file:
                api = "aiplatform.googleapis.com" if c.region == "global" else f"{c.region}-aiplatform.googleapis.com"
                return (api, "oauth2.googleapis.com")
        return None

    #: The variables Claude Code authenticates with, in the order it prefers them: an
    #: ambient launch bills the first one set, else the /login of its config directory.
    _AUTH_ENV = ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN")

    def account(self, credential: Credential, model: str = "") -> str:
        """The account of a /login (its `oauthAccount.accountUuid` in the config directory's
        `.claude.json`), or of the token or key a credential holds; '' for Bedrock, Vertex,
        workload identity, or a secret that cannot be read."""
        c = credential
        try:
            match c:
                case Ambient():
                    held = next((self._base_env[k] for k in self._AUTH_ENV if self._base_env.get(k)), "")
                    if held:
                        return account_digest(ACCOUNT_SECRET, held)
                    return login_account(self._base_env.get("CLAUDE_CONFIG_DIR"))
                case Subscription():
                    return login_account(str(c.config_dir) if c.config_dir else self._base_env.get("CLAUDE_CONFIG_DIR"))
                case ApiKey():
                    return account_digest(ACCOUNT_SECRET, c.key.resolve(self._base_env))
                case OAuthToken():
                    return account_digest(ACCOUNT_SECRET, c.token.resolve(self._base_env))
                case Gateway() if c.token is not None:
                    return account_digest(ACCOUNT_SECRET, c.token.resolve(self._base_env))
        except CredentialError:
            return ""
        return ""

    #: What `apiKeySource` in claude's init event reads for each credential type
    #: (checked against the real CLI). Types not listed are not checked.
    _API_KEY_SOURCE = {"api_key": "ANTHROPIC_API_KEY", "subscription": "none", "oauth_token": "none"}

    def attest(self, launch_result: LaunchResult, credential: Credential) -> str | None:
        want = self._API_KEY_SOURCE.get(credential.type)
        got = launch_result.api_key_source
        if want is None or not got or got == want:
            return None
        return f"claude reports apiKeySource={got!r}; {credential.label} ({credential.type}) gives {want!r}"

    def _isolated_dir(self, label: str, which: str, create: bool = True) -> str:
        """An empty directory per launch label (a resumed launch keeps its label, and so
        its session), removed when this process exits."""
        return str(self.scratch(label, which, create=create))

    def discard_session(self, launch: Launch, session_id: str) -> None:
        """Remove the transcript `resumable` made Claude keep.

        Claude writes it under its own config dir, at
        `projects/<cwd slug>/<id>.jsonl` with an optional `<id>/` beside it
        (subagent transcripts, tool results). The slug is Claude's
        encoding of the cwd, so the id is looked up across project dirs
        rather than re-derived. A caller who asked for persistence keeps
        its session.
        """
        if launch.persist_session or not _SESSION_ID_RE.match(session_id or ""):
            return
        try:
            config_dir = self.bind_credential(launch.credential, launch.model, label=launch.label).env.get("CLAUDE_CONFIG_DIR")
        except CredentialError:
            config_dir = None
        root = Path(config_dir or self._base_env.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude") / "projects"
        for hit in root.glob(f"*/{session_id}.jsonl"):
            hit.unlink(missing_ok=True)
            side = hit.with_suffix("")
            if side.is_dir():
                shutil.rmtree(side, ignore_errors=True)

    def argv(self, launch: Launch) -> list[str]:
        """Assemble argv. Variable-length options stay last so they cannot
        swallow the next argument. A confined launch whose kind asks for its add-ons loads the
        plugins installed for the user (`installed_plugins`) and reads the user's skills, agents
        and commands (`--setting-sources user`, unless the launch names its own sources); the
        user's settings files are not in its state directory."""
        g = launch.limits
        a = [self.binary, "-p"]
        add_ons = confined_state() is not None and launch.confinement is not None and launch.confinement.add_ons
        for plug in (*launch.plugin_dirs, *(installed_plugins(self._config_dir(launch.credential)) if add_ons else ())):
            a += ["--plugin-dir", plug]
        if not via_stdin(launch):
            a.append(launch.prompt)
        a += ["--model", launch.model, "--output-format", "stream-json", "--verbose"]
        if launch.fallback_model:
            a += ["--fallback-model", launch.fallback_model]
        if launch.resume:
            # `--session-id` names a new session; with `--resume` it would
            # demand `--fork-session`, and the point is to stay in this one.
            a += ["--resume", launch.resume]
        elif launch.session_id:
            a += ["--session-id", launch.session_id]
        if launch.permission_mode:
            a += ["--permission-mode", launch.permission_mode]
        if launch.permission_prompts and self._version_tuple() >= PERMISSION_PROMPTS_MIN:
            a += ["--permission-prompts", launch.permission_prompts]
        if launch.role:
            a += ["--agent", launch.role]
        if launch.effort:
            a += ["--effort", launch.effort]
        out = writable_out(launch)
        if out is not None:  # the run's `out/`, outside the cwd: where the agent writes its outputs
            a += ["--add-dir", str(out)]
        for root in readable_roots(launch):  # an input root outside the cwd: where the agent reads input files
            a += ["--add-dir", str(root)]
        # Each text in a file of the launch's own (`_text_file`): one past 131072 bytes would
        # keep the process from starting. Claude Code reads it as UTF-8.
        if launch.system_prompt is not None:
            a += ["--system-prompt-file", str(self._text_file(launch, "system-prompt.md", launch.system_prompt))]
        if launch.append_system_prompt is not None:
            a += ["--append-system-prompt-file", str(self._text_file(launch, "append-system-prompt.md", launch.append_system_prompt))]
        if launch.json_schema is not None:
            a += ["--json-schema", json.dumps(launch.json_schema, ensure_ascii=False)]
        if launch.settings is not None:
            a += ["--settings", launch.settings]
        sources = launch.setting_sources if launch.setting_sources is not None else "user" if add_ons else DEFAULT_SETTING_SOURCES
        a += ["--setting-sources", sources]
        if launch.mcp_config is not None:
            a += ["--mcp-config", launch.mcp_config]
        if launch.strict_mcp:
            a += ["--strict-mcp-config"]
        if not launch.persist_session:
            a += ["--no-session-persistence"]
        if launch.exclude_dynamic_sections:
            a += ["--exclude-dynamic-system-prompt-sections"]
        if g.max_turns is not None:
            a += ["--max-turns", str(g.max_turns)]
        if g.max_budget_usd is not None:
            a += ["--max-budget-usd", str(g.max_budget_usd)]
        if launch.allowed_tools:
            a += ["--allowedTools", *launch.allowed_tools]
        if g.disallowed_tools:
            a += ["--disallowedTools", *g.disallowed_tools]
        if launch.tools is not None:
            a += ["--tools", ",".join(launch.tools) if launch.tools else ""]
        return a

    def _version_tuple(self) -> tuple[int, ...]:
        """`claude --version` as a number tuple. Unparseable means (0,)
        (version-gated flags stay off)."""
        try:
            return tuple(int(x) for x in self.version().split(".")[:3])
        except ValueError:
            return (0,)
