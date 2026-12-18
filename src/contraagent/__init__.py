"""contraagent: run coding-agent CLIs as typed, supervised, observable tasks.

A pipeline declares its tasks (parameters, output, budget), implements each agent task as
a plugin, and writes the flow as a plain function:

    from contraagent import Pipeline, agent_task

    summarize = agent_task("summarize", plugin="plugins/summarize", params=Doc, output=Summary)

    def docs(units):
        for u in units:
            summarize(u, path=f"in/{u}.md")

    Pipeline("pipeline.toml").run(docs, units=["alpha", "beta"])

The public modules: `contraagent` (this one: tasks, flows, the pipeline, validators, the
values callbacks are given, the errors), `contraagent.config` (credentials, routes,
budgets, quota readings), `contraagent.backends` (the coding agents), `contraagent.engine`
(the runners and schedulers underneath a pipeline), `contraagent.plugins`,
`contraagent.monitor` (with `contraagent.monitor.api`, its HTTP responses) and
`contraagent.testing`. `contraagent docs` prints the documentation.
"""

from contraagent._internal.backends.credentials import CredentialError
from contraagent._internal.backends.launch import Confinement
from contraagent._internal.backends.process import LaunchError
from contraagent._internal.contracts.input_file import InputFile
from contraagent._internal.contracts.rows import Rows
from contraagent._internal.contracts.validators import CommandValidator, Validator
from contraagent._internal.dispatch.flow import (
    Arrivals,
    Ask,
    Asks,
    Deadline,
    EmittedRows,
    SentNotice,
    TaskDeferred,
    TaskFailed,
    arrivals,
    deadline,
    time_box,
)
from contraagent._internal.dispatch.interceptors import ResultEnricher, TaskScope
from contraagent._internal.dispatch.records import (
    Changes,
    DeferralCause,
    Frame,
    Hop,
    HopConfinement,
    Loop,
    OtherModel,
    Played,
    Raised,
    RefusedRequest,
    SafetyStop,
    SkippedHop,
    TokenUsage,
)
from contraagent._internal.dispatch.task import Origin, Partial, Task, TaskResult, TimeBox
from contraagent._internal.errors import ContraagentDeprecationWarning, ContraagentError
from contraagent._internal.execution.adapter import McpServers
from contraagent._internal.execution.pipeline_files import (
    EmitRefused,
    NoCurrentRun,
    emit,
    emitted,
    log,
    milestone,
    notices,
    pipeline_table,
    remember,
    save,
)
from contraagent._internal.execution.recording import RecordingError
from contraagent._internal.execution.recording_import import RecordingImport, import_recording
from contraagent._internal.execution.resume_from import EarlierRunError
from contraagent._internal.execution.run import RunExists, RunFormatError, RunLocked
from contraagent._internal.execution.services import Service, ServiceFailed, restart_service, service_address, service_stop_cause
from contraagent._internal.pipeline.check import CheckReport
from contraagent._internal.pipeline.graph import Pending, TooManyPasses
from contraagent._internal.pipeline.loops import max_passes
from contraagent._internal.pipeline.pipeline import Pipeline, RunReport
from contraagent._internal.pipeline.spec import AgentTask, Implementations, OutsideState, PythonTask, agent_task, python_task
from contraagent._internal.plugins.plugin import PluginError
from contraagent._internal.public import publish
from contraagent._internal.routing.config import ConfigError, PerTask, PipelineConfig
from contraagent._internal.routing.plan import Overrides, RoutingError
from contraagent._internal.routing.preflight import PreflightStopped
from contraagent._internal.routing.quota import QuotaRule

__all__ = [
    "AgentTask",
    "Arrivals",
    "Ask",
    "Asks",
    "Changes",
    "CheckReport",
    "CommandValidator",
    "ConfigError",
    "Confinement",
    "ContraagentDeprecationWarning",
    "ContraagentError",
    "CredentialError",
    "Deadline",
    "DeferralCause",
    "EarlierRunError",
    "EmitRefused",
    "EmittedRows",
    "Frame",
    "Hop",
    "HopConfinement",
    "Implementations",
    "InputFile",
    "LaunchError",
    "Loop",
    "McpServers",
    "NoCurrentRun",
    "Origin",
    "OtherModel",
    "OutsideState",
    "Overrides",
    "Partial",
    "Pending",
    "PerTask",
    "Pipeline",
    "PipelineConfig",
    "Played",
    "PluginError",
    "PreflightStopped",
    "PythonTask",
    "QuotaRule",
    "Raised",
    "RecordingError",
    "RecordingImport",
    "RefusedRequest",
    "ResultEnricher",
    "RoutingError",
    "Rows",
    "RunExists",
    "RunFormatError",
    "RunLocked",
    "RunReport",
    "SafetyStop",
    "SentNotice",
    "Service",
    "ServiceFailed",
    "SkippedHop",
    "Task",
    "TaskDeferred",
    "TaskFailed",
    "TaskResult",
    "TaskScope",
    "TimeBox",
    "TokenUsage",
    "TooManyPasses",
    "Validator",
    "agent_task",
    "arrivals",
    "deadline",
    "emit",
    "emitted",
    "import_recording",
    "log",
    "max_passes",
    "milestone",
    "notices",
    "pipeline_table",
    "python_task",
    "remember",
    "restart_service",
    "save",
    "service_address",
    "service_stop_cause",
    "time_box",
]

publish(__name__, __all__)
