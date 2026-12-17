"""A worker for the tests of confined launches: `contraagent worker`, whose coding agent `stub`
runs `attempts.py` as its process. Each argument names a bubblewrap option the worker leaves out
(`--disable-userns`), so a test sees the canary fail when a mechanism is missing. A launch on a
login gets a copy of the file `ATTEMPT_LOGIN_SOURCE` (the worker's variable) names, a login of
the form `{"account": ..., "fresh": ...}`."""

import argparse
import json
import os
import sys
from pathlib import Path

from contraagent._internal.backends import register_backend
from contraagent._internal.backends.base import Backend
from contraagent._internal.backends.credentials import Credential, CredentialBinding
from contraagent._internal.backends.launch import Launch, LaunchResult, Login, Needs, Stop
from contraagent._internal.backends.logins import LoginFile
from contraagent._internal.backends.process import run_process
from contraagent._internal.remote import bwrap, serve

HERE = Path(__file__).resolve().parent


class Attempts(Backend):
    """A coding agent whose process tries what a confinement allows and refuses, and writes what
    each attempt gave as its output."""

    name = "stub"

    def argv(self, launch: Launch) -> list[str]:
        return [sys.executable, "-I", str(HERE / "attempts.py")]

    def env(self, launch: Launch) -> dict[str, str]:
        return dict(launch.env)

    def bind_credential(
        self, credential: Credential, model: str = "", *, env: dict[str, str] | None = None, label: str = ""
    ) -> CredentialBinding:
        """Any credential, with no variable: the process calls no API."""
        return CredentialBinding(isolated=True)

    def confined(self, launch: Launch) -> Needs | None:
        login = os.environ.get("ATTEMPT_LOGIN_SOURCE", "") if launch.credential.type in ("subscription", "ambient") else ""
        return Needs(install=(str(HERE),), login=LoginFile(Path(login)) if login else None)

    def read_login(self, data: bytes) -> Login | None:
        try:
            found = json.loads(data)
            return Login(found["account"], int(found["fresh"]))
        except (ValueError, KeyError, TypeError):
            return None

    def run(self, launch: Launch) -> LaunchResult:
        _, err, code, _ = run_process(self.argv(launch), self.env(launch), launch)
        ok = code == 0
        stop = Stop.COMPLETED if ok else Stop.ERROR
        return LaunchResult(label=launch.label, agent=self.name, stop=stop, ok=ok, exit_code=code, stderr_tail=err[-300:])


arguments = bwrap.arguments
left_out = set(sys.argv[1:])
bwrap.arguments = lambda plan: [a for a in arguments(plan) if a not in left_out]
register_backend("stub", Attempts)
sys.exit(serve.run(argparse.Namespace()))
