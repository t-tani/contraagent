"""What an operator gives a pipeline: the config file and what it holds, and the values and
callbacks of `Pipeline(...)` that are not a flow's.

`PipelineConfig` reads `pipeline.toml` (its run table, `[run]`, its task tables, its
credentials and workers), or a mapping of the same shape; `KindConfig`, `Route`, the
credentials, `WorkerSpec` and `Limits` are the values it holds. `TaskTable` is a task table
as code gives it, a declaration's defaults (`agent_task(table=)`), and `Confinement` its
`confinement`; `PerTask` is what one task that claims a name needs of the host
(`[run.claim_capacity]`). `Overrides` outrank the config (`Pipeline(overrides=)`). The
callbacks: a `QuotaRule` is given a credential's `QuotaReading`; a `TaskScope` and a
`ResultEnricher` see each attempt of a task; `McpServers` gives an agent task's coding agent
its MCP servers.
"""

from contraagent._internal.backends.credentials import (
    AMBIENT,
    Ambient,
    ApiKey,
    Bedrock,
    Credential,
    Gateway,
    OAuthToken,
    Pool,
    Secret,
    Subscription,
    Vertex,
    WorkloadIdentity,
)
from contraagent._internal.backends.launch import Confinement, Limits
from contraagent._internal.dispatch.interceptors import ResultEnricher, TaskScope
from contraagent._internal.dispatch.records import QuotaReading, QuotaWindow
from contraagent._internal.execution.adapter import McpServers
from contraagent._internal.public import publish
from contraagent._internal.routing.config import PerTask, PipelineConfig, TaskTable, WorkerSpec
from contraagent._internal.routing.kind_config import KindConfig
from contraagent._internal.routing.plan import Overrides
from contraagent._internal.routing.quota import QuotaRule
from contraagent._internal.routing.router import Route

__all__ = [
    "AMBIENT",
    "Ambient",
    "ApiKey",
    "Bedrock",
    "Confinement",
    "Credential",
    "Gateway",
    "KindConfig",
    "Limits",
    "McpServers",
    "OAuthToken",
    "Overrides",
    "PerTask",
    "PipelineConfig",
    "Pool",
    "QuotaReading",
    "QuotaRule",
    "QuotaWindow",
    "ResultEnricher",
    "Route",
    "Secret",
    "Subscription",
    "TaskScope",
    "TaskTable",
    "Vertex",
    "WorkerSpec",
    "WorkloadIdentity",
]

publish(__name__, __all__)
