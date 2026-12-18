"""Orders a leading agent gives, each started once: one key, one launch.

`plan` reads a request and emits an order as a row for each piece of work the request needs
(`emits=Order`). It may give an order again as it works, with the same id. `run_orders`
starts a `work` task for each order as the row comes, keyed by the order's id and called
with `.options(once=True)`: an order given again names the task the first one created, so
the call gives that task, and each order launches once. An order given again with other
fields would raise `ValueError` at the call, for its params differ. A resume runs the flow
from its start: the rows of a `plan` it skips come again, the first call of each order
creates its task again, which the resume skips when it finished, and the next ones give it.
"""

from __future__ import annotations

from pydantic import BaseModel, ConfigDict, Field

from contraagent import Pending, agent_task


class Order(BaseModel):
    model_config = ConfigDict(json_schema_extra={"examples": [{"id": "order-1", "part": "the parser"}]})

    id: str = Field(description="the order's name, the same each time the order is given")
    part: str = Field(description="the part of the request the work is on")


class Plan(BaseModel):
    orders: int = Field(description="how many orders the plan gave, each counted once")


class Done(BaseModel):
    summary: str = Field(description="what the work did, in one sentence", examples=["The parser reads empty input."])


class WorkParams(BaseModel):
    order: Order = Field(description="the order to carry out")


plan = agent_task(
    "plan",
    instructions="Read the request ${unit} and emit an order for each piece of work it needs.",
    output=Plan,
    emits=Order,
    table={"max_emitted": 50, "max_turns": 50, "timeout_s": 1800},
)
work = agent_task(
    "work",
    params=WorkParams,
    instructions="Carry out params.order on the part it names.",
    output=Done,
    table={"max_turns": 50, "timeout_s": 1800},
)


async def run_orders(request: str) -> dict[str, str]:
    """The summary of the work of each order `plan` gave for `request`, by the order's id."""
    started: list[tuple[str, Pending[Done]]] = []
    async for order in plan(request).emitted():
        started.append((order.id, work.options(key=f"work-{order.id}", once=True)(order.part, WorkParams(order=order))))
    return {order_id: (await pending).summary for order_id, pending in started}
