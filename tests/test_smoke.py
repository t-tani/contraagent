import pytest

import contraagent
from contraagent._internal.backends import known_agents
from contraagent._internal.routing import load_fallbacks
from contraagent.backends import create_backend
from contraagent.config import Route
from contraagent.engine import Router


def test_create_backend():
    assert type(create_backend("claude")).__name__ == "ClaudeBackend"
    assert known_agents() == ("claude", "omp", "omp-rpc", "opencode", "pi", "codex", "agy")
    assert type(create_backend("opencode")).__name__ == "OpencodeBackend"
    with pytest.raises(KeyError):
        create_backend("nope")


def test_fallbacks_from_toml(tmp_path):
    f = tmp_path / "c.toml"
    f.write_text('[[defaults.fallbacks]]\nagent="omp"\nmodel="m1"\n')
    chain = load_fallbacks(f)
    assert chain == (Route("omp", "m1"),)
    router = Router(Route("claude", "opus"), chain)
    assert router.routes[1].identity == ("omp", "m1", "")


def test_unknown_agent_rejected(tmp_path):
    f = tmp_path / "c.toml"
    f.write_text('[[defaults.fallbacks]]\nagent="x"\nmodel="m"\n')
    with pytest.raises(contraagent.ConfigError, match="unknown agent 'x'") as caught:
        load_fallbacks(f)
    assert isinstance(caught.value, ValueError)  # still what callers caught before


def test_every_deliberate_error_shares_one_base():
    for cls in (
        contraagent.ConfigError,
        contraagent.RoutingError,
        contraagent.CredentialError,
        contraagent.LaunchError,
        contraagent.RunLocked,
        contraagent.PluginError,
    ):
        assert issubclass(cls, contraagent.ContraagentError), cls


def test_a_table_the_config_does_not_define_is_refused_not_ignored(tmp_path):
    from contraagent import ConfigError
    from contraagent.config import PipelineConfig

    f = tmp_path / "c.toml"
    f.write_text('[[default.fallbacks]]\nagent = "omp"\nmodel = "m"\n')
    with pytest.raises(ConfigError, match=r"the file has unknown keys 'default' \(did you mean defaults\?\)"):
        PipelineConfig.load(f).unknown_tables()


@pytest.mark.parametrize(
    ("table", "said"),
    [
        ('[workers.box]\ncommand = ["x"]\ngrace_s = 5\n', "'grace_s' (renamed to timeout_grace_s)"),
        (
            "[tasks.write]\nkeep_failed_changes = true\n",
            "'keep_failed_changes' (moved to the declaration, agent_task(keep_failed_changes=))",
        ),
        ('[tasks.write]\npartial_on = ["timeout"]\n', "'partial_on' (moved to the declaration, agent_task(partial_on=))"),
    ],
)
def test_a_key_of_0_14_that_moved_is_refused_with_where_it_went(tmp_path, table, said):
    """A key 0.14.0 read and this release does not is named with its new place, not with a
    guess at a near key (`grace_s` is near `kill_grace_s`)."""
    from contraagent import ConfigError
    from contraagent.config import PipelineConfig

    f = tmp_path / "c.toml"
    f.write_text(table)
    config = PipelineConfig.load(f)
    with pytest.raises(ConfigError) as caught:
        config.workers() if "workers" in table else config.task_tables()
    assert said in str(caught.value) and "did you mean" not in str(caught.value)
