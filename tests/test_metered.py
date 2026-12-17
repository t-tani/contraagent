"""Whether a credential is charged money for each call (`Backend.metered`), and what a launch on
one costs: on a metered credential what its coding agent reports, on a flat-rate login 0, with
what the agent reported at list prices kept apart as the launch's list-price estimate.

The tests run with an empty home (`conftest.py`): each one writes the logins it needs."""

from __future__ import annotations

import json
import sqlite3
from contextlib import closing
from pathlib import Path

import pytest

from contraagent import ConfigError, PipelineConfig, RoutingError
from contraagent._internal.backends.base import is_metered
from contraagent._internal.backends.launch import Launch, LaunchResult
from contraagent.backends import AgyBackend, Backend, ClaudeBackend, CodexBackend, OmpBackend, OpencodeBackend, PiBackend
from contraagent.config import AMBIENT, Ambient, ApiKey, Bedrock, Gateway, Limits, OAuthToken, Subscription, Vertex
from contraagent.engine import RoutingPlan

FIXTURES = Path(__file__).parent / "fixtures"


def write(path: Path, value: object) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value) if not isinstance(value, str) else value, encoding="utf-8")
    return path


# --- each coding agent tells a metered credential from a flat-rate login -------------------


def test_by_default_a_subscription_and_an_oauth_token_are_flat_rate_and_every_other_credential_is_metered():
    class Plain(Backend):
        name = "plain"

        def argv(self, launch):
            return []

        def env(self, launch):
            return {}

    plain = Plain(base_env={})
    assert not plain.metered(Subscription(name="s")) and not plain.metered(OAuthToken(name="t", token="env:T"))
    for metered in (AMBIENT, ApiKey(name="k", key="env:K"), Gateway(name="g", base_url="http://x"), Bedrock(name="b", region="r")):
        assert plain.metered(metered), metered.type
    assert plain.metered(Vertex(name="v", project="p", region="r"))


def test_claude_code_ambient_is_metered_on_a_key_or_a_cloud_and_flat_rate_on_a_subscription_s_login(tmp_path):
    home = tmp_path / "home"
    env = {"HOME": str(home)}
    assert ClaudeBackend(base_env=env).metered(AMBIENT)  # no login: cannot tell
    write(home / ".claude" / ".credentials.json", {"claudeAiOauth": {"accessToken": "a", "subscriptionType": "max"}})
    assert not ClaudeBackend(base_env=env).metered(AMBIENT)
    for var in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX"):
        assert ClaudeBackend(base_env={**env, var: "1"}).metered(AMBIENT), var  # before the login
    assert not ClaudeBackend(base_env={"HOME": str(tmp_path), "CLAUDE_CODE_OAUTH_TOKEN": "t"}).metered(AMBIENT)
    # Where the tokens are in a keychain, `.claude.json` says how the account is billed.
    keychain = tmp_path / "keychain"
    write(keychain / ".claude.json", {"oauthAccount": {"accountUuid": "u", "billingType": "stripe_subscription"}})
    assert not ClaudeBackend(base_env={"HOME": str(keychain)}).metered(AMBIENT)
    console = tmp_path / "console"
    write(console / ".claude.json", {"oauthAccount": {"accountUuid": "u", "billingType": "prepaid"}, "primaryApiKey": "sk"})
    assert ClaudeBackend(base_env={"HOME": str(console)}).metered(AMBIENT)
    named = tmp_path / "named"
    write(named / ".credentials.json", {"claudeAiOauth": {"accessToken": "a", "scopes": ["user:inference"]}})
    assert not ClaudeBackend(base_env={"HOME": str(tmp_path), "CLAUDE_CONFIG_DIR": str(named)}).metered(AMBIENT)
    claude = ClaudeBackend(base_env=env)
    assert not claude.metered(Subscription(name="s")) and not claude.metered(OAuthToken(name="t", token="env:T"))
    assert claude.metered(ApiKey(name="k", key="env:K")) and claude.metered(Bedrock(name="b", region="r"))


def test_codex_ambient_is_flat_rate_on_a_chatgpt_login_and_metered_on_a_key(tmp_path):
    home = tmp_path / "codex"
    env = {"HOME": str(tmp_path), "CODEX_HOME": str(home)}
    assert CodexBackend(base_env=env).metered(AMBIENT)  # no login
    write(home / "auth.json", {"auth_mode": "chatgpt", "tokens": {}})
    assert not CodexBackend(base_env=env).metered(AMBIENT)
    assert CodexBackend(base_env={**env, "CODEX_API_KEY": "sk"}).metered(AMBIENT)
    assert CodexBackend(base_env={**env, "OPENAI_API_KEY": "sk"}).metered(AMBIENT)
    write(home / "config.toml", 'model_provider = "openrouter"\n')
    assert CodexBackend(base_env=env).metered(AMBIENT)  # the login is not what it bills
    write(home / "config.toml", "")
    write(home / "auth.json", {"auth_mode": "apikey", "OPENAI_API_KEY": "sk"})
    assert CodexBackend(base_env=env).metered(AMBIENT)
    codex = CodexBackend(base_env=env)
    assert not codex.metered(Subscription(name="s", provider="openai")) and codex.metered(ApiKey(name="k", provider="openai", key="env:K"))


def test_opencode_goes_by_the_login_it_stores_for_the_model_s_provider(tmp_path):
    data = tmp_path / "data"
    env = {"HOME": str(tmp_path), "XDG_DATA_HOME": str(data)}
    write(data / "opencode" / "auth.json", {"openai": {"type": "oauth"}, "opencode": {"type": "api", "key": "k"}})
    opencode = OpencodeBackend(base_env=env)
    assert not opencode.metered(AMBIENT, "openai/gpt-5.6-luna")  # the ChatGPT login
    assert opencode.metered(AMBIENT, "opencode/claude-haiku-4-5")  # a stored key
    assert opencode.metered(AMBIENT, "anthropic/claude-haiku-4-5")  # no login: a key in the environment
    assert not opencode.metered(Subscription(name="s", provider="openai"), "openai/gpt-5.6-luna")
    assert opencode.metered(Subscription(name="s", provider="opencode"), "opencode/claude-haiku-4-5")
    assert opencode.metered(ApiKey(name="k", provider="openai", key="env:K"), "openai/gpt-5.6-luna")


def test_an_opencode_key_on_a_go_model_bills_the_go_subscription_and_on_zen_pays_as_it_goes(tmp_path, monkeypatch):
    """One OpenCode key serves Zen (`opencode`, pay as you go) and Go (`opencode-go`, a
    subscription whose windows bound it): opencode, pi and omp alike."""
    monkeypatch.chdir(tmp_path)
    data = tmp_path / "data"
    write(data / "opencode" / "auth.json", {"opencode": {"type": "api", "key": "k"}, "opencode-go": {"type": "api", "key": "k"}})
    env = {"HOME": str(tmp_path), "XDG_DATA_HOME": str(data), "PI_CODING_AGENT_DIR": str(tmp_path / "agent"), "OPENCODE_API_KEY": "k"}
    key = ApiKey(name="k", provider="opencode-go", key="env:OPENCODE_API_KEY")
    for backend in (OpencodeBackend(base_env=env), PiBackend(base_env=env), OmpBackend(base_env=env)):
        assert not backend.metered(AMBIENT, "opencode-go/glm-5.3") and not backend.metered(key, "opencode-go/glm-5.3"), backend.name
        assert backend.metered(Gateway(name="g", base_url="http://x", provider="opencode-go"), "opencode-go/glm-5.3"), backend.name
    assert OpencodeBackend(base_env=env).metered(AMBIENT, "opencode/claude-haiku-5-5")
    assert OmpBackend(base_env=env).metered(AMBIENT, "opencode-zen/claude-haiku-5-5")


def test_pi_goes_by_the_login_it_keeps_for_the_model_s_provider(tmp_path):
    agent = tmp_path / "agent"
    write(agent / "auth.json", {"openai": {"type": "oauth"}, "anthropic": {"type": "api_key", "key": "k"}})
    pi = PiBackend(base_env={"HOME": str(tmp_path), "PI_CODING_AGENT_DIR": str(agent)})
    assert not pi.metered(AMBIENT, "openai/gpt-5.6-luna") and pi.metered(AMBIENT, "anthropic/claude-haiku-5-5")
    assert pi.metered(AMBIENT, "google/gemini-x")  # no login: a key in the environment
    assert not pi.metered(Subscription(name="s", provider="openai"), "openai/gpt-5.6-luna")
    other = tmp_path / "other"
    write(other / "auth.json", {"openai": {"type": "api_key", "key": "k"}})
    assert pi.metered(Subscription(name="s", provider="openai", config_dir=other), "openai/gpt-5.6-luna")
    assert pi.metered(ApiKey(name="k", provider="openai", key="env:K"), "openai/gpt-5.6-luna")


def _omp_store(home: Path, *logins: tuple[str, str, str | None]) -> None:
    store = home / ".omp" / "agent" / "agent.db"
    store.parent.mkdir(parents=True, exist_ok=True)
    with closing(sqlite3.connect(store)) as db:
        db.execute("CREATE TABLE auth_credentials (id INTEGER PRIMARY KEY, provider TEXT, credential_type TEXT, disabled_cause TEXT)")
        db.executemany("INSERT INTO auth_credentials (provider, credential_type, disabled_cause) VALUES (?, ?, ?)", logins)
        db.commit()


def test_omp_goes_by_a_key_it_reads_then_the_login_it_stores_for_the_model_s_provider(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)  # the directory whose `.env` omp reads
    home = tmp_path / "home"
    env = {"HOME": str(home)}
    model = "anthropic/claude-haiku-5-5"
    assert OmpBackend(base_env=env).metered(AMBIENT, model)  # no login
    _omp_store(home, ("anthropic", "oauth", "deleted by user"), ("anthropic", "oauth", None), ("openai-codex", "api_key", None))
    assert not OmpBackend(base_env=env).metered(AMBIENT, model)
    assert OmpBackend(base_env=env).metered(AMBIENT, "openai-codex/gpt-5.6-luna")
    assert OmpBackend(base_env={**env, "ANTHROPIC_API_KEY": "sk"}).metered(AMBIENT, model)
    assert not OmpBackend(base_env={**env, "ANTHROPIC_OAUTH_TOKEN": "t", "ANTHROPIC_API_KEY": "sk"}).metered(AMBIENT, model)
    write(tmp_path / ".env", "ANTHROPIC_API_KEY=sk\n")
    assert OmpBackend(base_env=env).metered(AMBIENT, model)
    omp = OmpBackend(base_env=env)
    assert not omp.metered(Subscription(name="s"), model) and omp.metered(ApiKey(name="k", key="env:K"), model)


def test_agy_ambient_is_its_google_login_unless_its_settings_name_the_gemini_api(tmp_path):
    env = {"HOME": str(tmp_path)}
    assert not AgyBackend(base_env=env).metered(AMBIENT)
    write(tmp_path / ".gemini" / "antigravity-cli" / "settings.json", {"modelProvider": "gemini"})
    assert AgyBackend(base_env=env).metered(AMBIENT)
    agy = AgyBackend(base_env=env)
    assert not agy.metered(Subscription(name="s", provider="google")) and agy.metered(ApiKey(name="k", provider="google", key="env:K"))


# --- the readers on recorded launches, on a key and on a subscription --------------------------

#: Each coding agent's recorded launch, the model it ran, whether its reader reads a cost there
#: (else an unknown one), and the provider of its credentials. Claude Code, omp and pi ran on a
#: subscription's login and reported list prices all the same. opencode's ran on its ChatGPT
#: login, which prices the model at 0 for every call: an unknown cost to its reader. Codex and
#: agy report none.
RECORDED = [
    (ClaudeBackend, "claude/2.1.346/json.jsonl", "claude-haiku-5-5", True, "anthropic"),
    (OmpBackend, "omp/19.6.0/json.jsonl", "anthropic/claude-haiku-5-5", True, "anthropic"),
    (PiBackend, "pi/1.2.0/json.jsonl", "openai/gpt-5.6-luna", True, "openai"),
    (OpencodeBackend, "opencode/1.19.0/json.jsonl", "openai/gpt-5.6-luna", False, "openai"),
    (CodexBackend, "codex/0.162.1/json.jsonl", "gpt-5.6-luna", False, "openai"),
    (AgyBackend, "agy/1.5.30/json.jsonl", "gemini-3.8-flash-high", False, "google"),
]


def played(backend: Backend, fixture: str, launch: Launch, monkeypatch) -> tuple[LaunchResult, Limits]:
    """`backend.run(launch)` on the recorded output `fixture`, as its reader folds it: the result,
    and the budget the launch ran under."""
    ran: list[Limits] = []

    def run(launch: Launch, started_at: str, t0: float) -> LaunchResult:
        ran.append(launch.limits)
        fold = backend.fold(launch).read((FIXTURES / fixture).read_bytes())
        return fold.result(launch, backend.name, exit_code=0, killed=None)

    monkeypatch.setattr(backend, "_run", run)
    monkeypatch.setattr(backend, "usage_reading", lambda launch: None)
    return backend.run(launch), ran[0]


@pytest.mark.filterwarnings("ignore")
@pytest.mark.parametrize(("cls", "fixture", "model", "reported", "provider"), RECORDED, ids=[r[0].name for r in RECORDED])
def test_a_launch_on_a_key_costs_what_its_reader_reads_and_on_a_subscription_0_with_that_as_its_estimate(
    tmp_path, monkeypatch, cls, fixture, model, reported, provider
):
    key = ApiKey(name="key", provider=provider, key="env:K")
    login = Subscription(name="plan", provider=provider)
    # opencode and pi go by the login they store, which a `subscription` names.
    write(tmp_path / ".local" / "share" / "opencode" / "auth.json", {"openai": {"type": "oauth"}})
    write(tmp_path / ".pi" / "agent" / "auth.json", {"openai": {"type": "oauth"}})
    backend = cls(base_env={"HOME": str(tmp_path), "PI_CODING_AGENT_DIR": str(tmp_path / ".pi" / "agent"), "K": "sk"})
    assert backend.metered(key, model) and not backend.metered(login, model)
    capped = Limits(timeout_s=30, max_budget_usd=1.0)
    on_key, limits = played(backend, fixture, Launch(prompt="p", label="t", model=model, credential=key, limits=capped), monkeypatch)
    assert (on_key.cost_usd is not None and on_key.cost_usd > 0) if reported else on_key.cost_usd is None
    assert on_key.list_price_usd is None and limits.max_budget_usd == 1.0
    assert (on_key.billing, on_key.billing_from) == ("metered", "agent")
    on_login, limits = played(backend, fixture, Launch(prompt="p", label="t", model=model, credential=login, limits=capped), monkeypatch)
    assert on_login.cost_usd == 0.0 and on_login.list_price_usd == on_key.cost_usd  # the reported amount: an estimate
    assert (on_login.billing, on_login.billing_from) == ("flat-rate", "agent")
    assert limits.max_budget_usd is None  # no cost cap holds on a login
    assert all(m.cost_usd == 0.0 for m in on_login.other_models.values())


def test_claude_code_reports_a_list_price_on_a_subscription_which_is_the_estimate():
    """The recording ran on a Claude subscription: Claude Code prices its calls from its own list
    (`costBasis` `list`) all the same."""
    result = [json.loads(line) for line in (FIXTURES / "claude" / "2.1.346" / "json.jsonl").read_text().splitlines()][-1]
    assert result["type"] == "result" and {u["costBasis"] for u in result["modelUsage"].values()} == {"list"}


# --- a credential's table declares its billing ---------------------------------------------


def test_a_declared_billing_wins_over_what_the_coding_agent_tells_and_none_leaves_it_to_the_agent(tmp_path):
    home = tmp_path / "home"
    write(home / ".claude" / ".credentials.json", {"claudeAiOauth": {"accessToken": "a", "subscriptionType": "max"}})
    login = ClaudeBackend(base_env={"HOME": str(home)})  # ambient finds a subscription's login: flat-rate
    keyed = ClaudeBackend(base_env={"HOME": str(home), "ANTHROPIC_API_KEY": "sk"})  # ambient finds a key: metered
    for backend in (login, keyed):
        assert is_metered(backend, Ambient(name="host", billing="metered"))
        assert not is_metered(backend, Ambient(name="host", billing="flat-rate"))
        assert is_metered(backend, Ambient(name="host")) == backend.metered(AMBIENT)
    assert not is_metered(login, ApiKey(name="k", key="env:K", billing="flat-rate"))
    assert is_metered(login, Subscription(name="s", billing="metered"))


def test_a_credential_table_takes_billing_but_a_pool_takes_none(tmp_path):
    credentials = PipelineConfig(
        {
            "credentials": {
                "host": {"type": "ambient", "billing": "flat-rate"},
                "key": {"type": "api_key", "key": "env:K", "billing": "metered"},
            }
        }
    ).credentials()
    assert (credentials["host"].billing, credentials["key"].billing, credentials["ambient"].billing) == ("flat-rate", "metered", None)
    with pytest.raises(ConfigError, match="each member of a pool is billed as it is; put billing on the members"):
        PipelineConfig(
            {"credentials": {"a": {"type": "subscription"}, "both": {"type": "pool", "members": ["a"], "billing": "flat-rate"}}}
        ).credentials()
    with pytest.raises(ConfigError, match=r"\[credentials.host\]"):
        PipelineConfig({"credentials": {"host": {"type": "ambient", "billing": "monthly"}}}).credentials()


def test_a_launch_costs_as_its_credential_s_declared_billing_says_whatever_the_agent_tells(tmp_path, monkeypatch):
    """Claude Code's recording reports a cost. A key declared flat-rate costs 0, runs under no cost
    cap and keeps the report as its estimate; a login declared metered costs the report."""
    backend = ClaudeBackend(base_env={"HOME": str(tmp_path), "K": "sk"})
    capped = Limits(timeout_s=30, max_budget_usd=1.0)
    fixture, model = "claude/2.1.346/json.jsonl", "claude-haiku-5-5"
    key = ApiKey(name="key", key="env:K", billing="flat-rate")
    on_key, limits = played(backend, fixture, Launch(prompt="p", label="t", model=model, credential=key, limits=capped), monkeypatch)
    assert on_key.cost_usd == 0.0 and on_key.list_price_usd and limits.max_budget_usd is None
    assert (on_key.billing, on_key.billing_from) == ("flat-rate", "declared")
    login = Subscription(name="plan", billing="metered")
    on_login, limits = played(backend, fixture, Launch(prompt="p", label="t", model=model, credential=login, limits=capped), monkeypatch)
    assert on_login.cost_usd == on_key.list_price_usd and on_login.list_price_usd is None and limits.max_budget_usd == 1.0
    assert (on_login.billing, on_login.billing_from) == ("metered", "declared")


def test_the_caps_of_money_judge_a_route_by_its_credential_s_declared_billing(tmp_path):
    """Codex reports no cost: under a spend cap its route is refused on a metered credential and
    accepted on a flat-rate one, as the credential's table declares, whatever Codex tells."""
    declared = {"w": {"max_turns": 5, "timeout_s": 60, "max_spend_usd": 2}}
    backends = {"codex": CodexBackend(base_env={"HOME": str(tmp_path)})}

    def plan(table: dict) -> RoutingPlan:
        config = {"credentials": {"c": table}, "defaults": {"agent": "codex", "model": "gpt-5.6-luna", "credential": "c"}}
        return RoutingPlan.build(PipelineConfig(config), ["w"], backends, declared=declared)

    plan({"type": "api_key", "provider": "openai", "key": "env:K", "billing": "flat-rate"})
    with pytest.raises(RoutingError, match="codex reports no cost to count it by; c is charged for each call"):
        plan({"type": "subscription", "provider": "openai", "billing": "metered"})
    plan({"type": "subscription", "provider": "openai"})  # Codex's ChatGPT login: flat-rate
