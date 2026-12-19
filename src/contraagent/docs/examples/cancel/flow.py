"""Probes whose findings stop being needed: the first blocking finding settles a review.

`review` runs one probe per concern about a change, each in a flow call of its own.
The flow call whose probe finds a blocking problem cancels the others, which closes them.
Their probes are called with `.options(cancel_unawaited=True)`, so a probe still queued is
not launched and a running one has its launch stopped: no flow call waits for their
findings any longer. A probe called without the option would run to its end, and its
finding would be in the run.

`review_security_first` does the same in one flow call: it queues every probe, reads the
security probe's finding first, and when it blocks the change, cancels the other probes
itself, with the reason (`Pending.cancel`). The run records each cancel, and a resume
does not start those probes again: the finding that led to the cancels ended ok, and a resume
keeps it.
"""

from __future__ import annotations

import asyncio

from pydantic import BaseModel, Field

from contraagent import agent_task


class Finding(BaseModel):
    blocking: bool = Field(description="the change must not be merged as it is")
    note: str = Field(examples=["The new endpoint reads the token from the query string."])


class ProbeParams(BaseModel):
    concern: str = Field(description="what to look for in the change")


probe = agent_task(
    "probe",
    params=ProbeParams,
    instructions="Read the change ${unit} and look for params.concern.",
    output=Finding,
    table={"max_turns": 10, "timeout_s": 600},
)

#: One probe per concern, by the name of its key.
CONCERNS = {
    "security": "a secret it exposes or a permission check it skips",
    "data": "stored data it can lose or corrupt",
    "license": "code it adds under a license the project cannot take",
}


async def run_probe(change: str, name: str, concern: str, probes: list[asyncio.Task[Finding]]) -> Finding:
    finding = await probe.options(key=f"probe-{change}-{name}", cancel_unawaited=True)(change, ProbeParams(concern=concern))
    if finding.blocking:  # the review is settled: the other probes' findings are not needed
        for other in probes:
            if other is not asyncio.current_task():
                other.cancel()
    return finding


async def review(change: str) -> str:
    probes: list[asyncio.Task[Finding]] = []
    for name, concern in CONCERNS.items():
        probes.append(asyncio.create_task(run_probe(change, name, concern, probes)))
    findings = await asyncio.gather(*probes, return_exceptions=True)
    blocked = [finding for finding in findings if isinstance(finding, Finding) and finding.blocking]
    return f"blocked: {blocked[0].note}" if blocked else "clear"


async def review_security_first(change: str) -> str:
    probes = {name: probe.options(key=f"probe-{change}-{name}")(change, ProbeParams(concern=concern)) for name, concern in CONCERNS.items()}
    security = await probes.pop("security")
    if security.blocking:
        for other in probes.values():
            other.cancel(f"the security probe blocks the change: {security.note}")
        return f"blocked: {security.note}"
    findings = [await other for other in probes.values()]
    blocked = [finding for finding in findings if finding.blocking]
    return f"blocked: {blocked[0].note}" if blocked else "clear"
