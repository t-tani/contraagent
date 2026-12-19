"""Work a Python task does once: a draft created on a server that may drop a connection.

`publish` creates a draft of a report on a publishing server, then sends it. A dropped
connection while it sends is worth a fresh attempt (`retry_on`), up to two more
(`retries=2`), and so is a resume after the run was killed. Neither creates a second
draft: `contraagent.checkpoint` records the draft's id the first time and gives it back
to every later run of the task with the same report.
"""

from __future__ import annotations

import itertools

from pydantic import BaseModel

import contraagent
from contraagent import python_task


class Desk:
    """A stand-in for a publishing server: `send` raises ConnectionError while the line is down."""

    def __init__(self) -> None:
        self.ids = itertools.count(1)
        self.drafts: dict[str, str] = {}
        self.sent: list[str] = []
        self.line_up = True

    def create_draft(self, text: str) -> dict[str, str]:
        draft = f"draft-{next(self.ids)}"
        self.drafts[draft] = text
        return {"id": draft}

    def send(self, draft: str) -> str:
        if not self.line_up:
            raise ConnectionError("the publishing server dropped the connection")
        self.sent.append(draft)
        return f"published {draft}"


desk = Desk()


class Report(BaseModel):
    title: str
    text: str


@python_task(retries=2, retry_on=(ConnectionError,))
def publish(unit: str, report: Report) -> str:
    """Publish `report`: one draft, whatever runs this again."""
    draft = contraagent.checkpoint("draft", lambda: desk.create_draft(report.text))
    return desk.send(draft["id"])


async def reports(titles: list[str]) -> list[str]:
    """Publish one report for each title."""
    return [await publish(title, Report(title=title, text=f"What we found about {title}.")) for title in titles]
