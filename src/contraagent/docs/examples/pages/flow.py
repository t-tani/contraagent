"""A Python task that emits rows, and goes on from them on a retry.

`fetch_pages` reads the issues of one project from a server, a page at a time, and
emits each page as a row (`emits=Page`) as soon as it has it; its output, the count of
issues, comes at its end. The flow summarizes each page as it comes, while the fetch
goes on. A dropped connection is worth a fresh attempt (`retry_on`), and the rows the
earlier attempts emitted stay emitted: the fresh attempt reads them back
(`contraagent.emitted()`) and fetches only the pages after them, so the flow is given
each page once.
"""

from __future__ import annotations

import asyncio

from pydantic import BaseModel, Field

import contraagent
from contraagent import Pending, agent_task, python_task


class IssueServer:
    """A stand-in for a server that lists a project's issues a page at a time: it drops the
    connection once on each (project, page) in `drops`."""

    def __init__(self, pages: dict[str, list[list[str]]], drops: set[tuple[str, int]] | None = None) -> None:
        self.pages = pages
        self.drops = set(drops or ())

    def count(self, project: str) -> int:
        return len(self.pages.get(project, []))

    def page(self, project: str, number: int) -> list[str]:
        if (project, number) in self.drops:
            self.drops.discard((project, number))
            raise ConnectionError(f"the connection dropped on page {number}")
        return self.pages[project][number - 1]


server = IssueServer({"api": [["login fails", "slow search"], ["typo on the home page"], ["export is empty"]]})


class Page(BaseModel):
    project: str
    number: int = Field(ge=1, description="the page's number, from 1")
    issues: list[str] = Field(description="the title of each issue on the page")


class Count(BaseModel):
    issues: int = Field(ge=0)


class Summary(BaseModel):
    text: str


class SummarizeParams(BaseModel):
    page: Page = Field(description="the page of issues to summarize")


@python_task(emits=Page, retries=2, retry_on=(ConnectionError,))
def fetch_pages(unit: str) -> Count:
    """Every page of the issues of project `unit`, each emitted as it is fetched."""
    pages = contraagent.emitted()  # the pages the earlier attempts emitted, in their order
    for number in range(len(pages) + 1, server.count(unit) + 1):
        page = Page(project=unit, number=number, issues=server.page(unit, number))
        contraagent.emit(page)
        pages.append(page)
    return Count(issues=sum(len(page.issues) for page in pages))


summarize = agent_task(
    "summarize",
    params=SummarizeParams,
    instructions="Summarize the issues in params.page in one sentence.",
    output=Summary,
    table={"max_turns": 5, "timeout_s": 300},
)


async def triage(project: str) -> list[str]:
    """A summary of each page of the issues of `project`, each one started as its page comes."""
    fetching = fetch_pages(project)
    summaries: list[Pending[Summary]] = []
    async for page in fetching.emitted():
        summaries.append(summarize(f"{project}-{page.number}", SummarizeParams(page=page)))
    await fetching  # the fetch's failure, past its retries, ends this flow call here
    return [summary.text for summary in await asyncio.gather(*summaries)]
