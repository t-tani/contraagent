// The tasks tab over the demo's `docs` run: every task of the plan is a row (two
// passes of review · gamma are two tasks), and every count of tasks agrees.
import { expect, test, type Page } from '@playwright/test';
import { feedReady } from './monitor.js';

test('the tasks tab counts and lists as many tasks as the header', async ({ page }) => {
  await page.goto('/?run=docs&tab=tasks');
  // The header says the run's state; its tooltip counts the tasks.
  const line = page.locator('header .runbtn .rs[data-ready]');
  await expect(line).toHaveAttribute('title', /\d+ of \d+ tasks done/);
  const total = Number(/\d+ of (\d+) tasks done/.exec((await line.getAttribute('title')) ?? '')?.[1]);
  expect(total).toBeGreaterThan(0);
  await expect(page.getByRole('tab', { name: /Tasks/ }).locator('.badge')).toHaveText(String(total));
  // The badge counts every task; the bar counts only while a filter is on: the rows shown of all.
  await expect(page.locator('ca-task-table tbody tr')).toHaveCount(total);
  await expect(page.locator('.filter .meta')).toHaveText('');
  await page.locator('ca-monitor .filter input').fill('zeta');
  await expect(page.locator('ca-task-table tbody tr')).toHaveCount(1);
  await expect(page.locator('.filter .meta')).toHaveText(`1 of ${total} tasks`);
  await page.locator('ca-monitor .filter input').fill('');
  await expect(page.locator('ca-task-table tbody tr')).toHaveCount(total);
  // Both passes of review · gamma, each its own row.
  const passes = page.locator('ca-task-table tbody tr', { hasText: 'gamma' }).filter({ hasText: 'review' }).locator('.pass');
  await expect(passes).toHaveCount(2);
  expect((await passes.allTextContents()).sort()).toEqual(['Pass 1', 'Pass 2']);
  // zeta's prepare failed, and its review loop created nothing after it.
  const zeta = page.locator('ca-task-table tbody tr', { hasText: 'zeta' });
  await expect(zeta).toHaveCount(1);
  await expect(zeta.locator('.pill')).toHaveText('failed');
  // A row opens its task beside the table, its row marked as the open one; the task can fill the view, and go back beside it.
  await zeta.click();
  await expect(page).toHaveURL(/tab=tasks&key=/);
  const inspector = page.locator('ca-monitor aside.taskpane');
  await expect(inspector.locator('ca-task-view')).toBeVisible();
  await expect(zeta).toHaveAttribute('aria-current', 'true');
  await inspector.getByRole('button', { name: 'Show full width' }).click();
  await expect(page).toHaveURL(/tab=stream&key=/);
  await expect(page.getByRole('tab', { name: 'Task detail' })).toHaveAttribute('aria-selected', 'true');
  await page.getByRole('button', { name: 'Show beside the view' }).click();
  await expect(page).toHaveURL(/tab=tasks&key=/);
  await inspector.getByRole('button', { name: 'Close task detail' }).click();
  await expect(page).toHaveURL(/tab=tasks$/);
  await expect(inspector).toHaveCount(0);
});

test("the tasks list keeps the pipeline's order; a column's header orders it, in the URL", async ({ page }) => {
  await page.goto('/?run=docs&tab=tasks');
  await feedReady(page);
  const names = page.locator('ca-task-table tbody tr [data-col="task"]');
  // the pipeline's order: each kind's tasks under the kind where its first task is
  await expect(names.first()).toContainText('prepare');
  const status = page.locator('ca-task-table thead button', { hasText: 'Status' });
  await status.click();
  await expect.poll(() => new URL(page.url()).searchParams.get('sort')).toBe('status');
  await expect(page.locator('ca-task-table tbody tr').first().locator('.pill')).toHaveText('failed');
  await status.click();
  await expect.poll(() => new URL(page.url()).searchParams.get('sort')).toBe('-status');
  // the Task column is the pipeline's order again
  await page.locator('ca-task-table thead button', { hasText: 'Task' }).click();
  await expect.poll(() => new URL(page.url()).searchParams.get('sort')).toBeNull();
  await expect(names.first()).toContainText('prepare');
});

/** The tag of the element that has the focus, through shadow roots. */
const focused = (page: Page) =>
  page.evaluate(() => {
    let el = document.activeElement;
    while (el?.shadowRoot?.activeElement) el = el.shadowRoot.activeElement;
    return el?.tagName ?? null;
  });

for (const [tab, list] of [
  ['tasks', 'ca-task-table'],
  ['journal', 'ca-journal-table'],
] as const) {
  test(`${list}: Tab reaches the first row, the arrow keys move, Enter opens the task`, async ({ page }) => {
    await page.goto(`/?run=docs&tab=${tab}`);
    // Every row is in once the feed has replayed: the first row stays the first.
    await feedReady(page);
    const rows = page.locator(`${list} tbody tr`);
    await expect(rows.first()).toBeVisible();
    await page.locator('ca-monitor .filter input').focus();
    let at = await focused(page);
    for (let i = 0; i < 30 && at !== 'TR'; i++) {
      await page.keyboard.press('Tab');
      at = await focused(page);
    }
    await expect(rows.first()).toBeFocused();
    await page.keyboard.press('ArrowDown');
    await expect(rows.nth(1)).toBeFocused();
    // Enter opens the task beside the list; the row keeps the focus, so the next row opens the same way.
    await page.keyboard.press('Enter');
    await expect(page).toHaveURL(new RegExp(`tab=${tab}&key=`));
    const first = new URL(page.url()).searchParams.get('key');
    expect(first).toBeTruthy();
    await expect(rows.nth(1)).toBeFocused();
    await page.keyboard.press('ArrowDown');
    await page.keyboard.press('Enter');
    await expect.poll(() => new URL(page.url()).searchParams.get('key')).not.toBe(first);
    // ] and [ step through the list beside the task; Escape closes it.
    const second = new URL(page.url()).searchParams.get('key');
    await page.keyboard.press(']');
    await expect.poll(() => new URL(page.url()).searchParams.get('key')).not.toBe(second);
    await page.keyboard.press('[');
    await expect.poll(() => new URL(page.url()).searchParams.get('key')).toBe(second);
    await page.keyboard.press('Escape');
    await expect.poll(() => new URL(page.url()).searchParams.get('key')).toBeNull();
  });
}

test('a task given earlier outputs names, by each param, the earlier task it came from', async ({ page }) => {
  await page.goto('/?run=docs&tab=stream&key=review-gamma&view=input');
  const view = page.locator('ca-task-view');
  const param = (name: string) => view.locator('table.params tr', { has: page.locator('td.jmono', { hasText: name }) });
  await expect(param('summary').locator('.from')).toHaveText('From summarize · gamma');
  // A task is given values, not files: it reads no input file of an earlier task.
  await expect(view).toContainText('No input files');
  await expect(view.locator('.upstream', { hasText: 'summarize · gamma' })).toHaveCount(1);
  await expect(view.locator('.upstream', { hasText: 'score · gamma' })).toHaveCount(1);
  // Every unit's score is equal; only gamma's own reached the flow call that created the review.
  await expect(param('score').locator('.from')).toHaveText('From score · gamma');
  await expect(view.locator('.upstream')).toHaveCount(2);
  await param('summary').locator('.from a').click();
  await expect(page).toHaveURL(/key=summarize-gamma/);
});

test('a partly done task: its reason in its header, its own status in the tasks list and the problems', async ({ page }) => {
  await page.goto('/?run=docs&tab=stream&key=python:score-epsilon&view=output');
  const view = page.locator('ca-task-view');
  await expect(view.locator('.tm-toggle .tm-state')).toHaveText('Partly done');
  await expect(view.locator('div.verdict')).toHaveText('the word counter is unavailable: words left at 0');
  await expect(view.locator('div.verdict')).toHaveAttribute('data-tone', 'attention');
  await expect(view.locator('.runchip.part')).toContainText('partly done');
  await page.goto('/?run=docs&tab=overview');
  await expect(page.locator('ca-overview .prob', { hasText: 'score · epsilon' })).toContainText('partly done');
});

test("a failed task names the flow call it stopped and where, and an earlier task's lineage", async ({ page }) => {
  await page.goto('/?run=docs&tab=stream&key=python:prepare-zeta');
  const view = page.locator('ca-task-view');
  await expect(view.locator('.taskmeta .stopped')).toHaveText(/^This failure stopped review_loop at (\S+\/)?tasks\.py:\d+$/);
  // review · gamma was given its summary and its figures: each earlier task says how. A param
  // names the task it was given ("From summarize · gamma"), so that task's row does not say it
  // again; a lineage the params do not show keeps its tag.
  await page.goto('/?run=docs&tab=stream&key=review-gamma&view=input');
  await expect(view.locator('.params .from', { hasText: 'summarize · gamma' })).toHaveText('From summarize · gamma');
  await expect(view.locator('.upstream', { hasText: 'summarize · gamma' })).toBeVisible();
  await expect(view.locator('.upstream', { hasText: 'summarize · gamma' }).locator('.lineage')).toHaveCount(0);
  const score = view.locator('.upstream', { hasText: 'score · gamma' }).locator('.lineage');
  await expect(score).toHaveText(['created after result']);
  await expect(score).toHaveAttribute('title', /created_from/);
});

test('what a task sent and was sent is one column: its emitted rows, a column per field, and the notices sent to it', async ({ page }) => {
  await page.goto('/?run=survey&tab=stream&key=survey-billing');
  await feedReady(page);
  const view = page.locator('ca-task-view');
  const tab = view.getByRole('tab', { name: /Sent and received/ });
  await expect(tab.locator('.badge')).toHaveText('5');
  await tab.click();
  await expect(page).toHaveURL(/view=life/);
  // The rows in the order emitted, a column per field; a notice a row as wide as the fields.
  const rows = view.locator('.erows tbody tr[data-item="row"]');
  await expect(rows).toHaveCount(3);
  await expect(rows.first().locator('td').nth(1)).toHaveText('f1');
  await expect(view.locator('.erows thead th')).toHaveText(['#Number', 'id', 'where', 'summary', 'Sent at']);
  await expect(view.locator('.lifeview .life .meta')).toHaveText(['3 emitted rows', '2 notices']);
  // The person's notice was handed after a turn; the flow's, of the id of the finding, came after the survey ended.
  const notices = view.locator('.erows tbody tr[data-item="notice"]');
  const person = notices.filter({ hasText: 'From a person' });
  await expect(person.locator('.nid')).toHaveCount(0);
  await expect(person.locator('.nout')).toContainText('✓ handed after tool calls');
  const flow = view.locator('.erows tbody tr').last();
  await expect(flow.locator('.nfrom')).toContainText('From flow code');
  await expect(flow.locator('.nid')).toHaveText('id f2');
  await expect(flow.locator('.nout')).toHaveText('✕ not sent: task ended');
  // A task that emitted no rows, asked nothing and was sent no notice has no such view.
  await page.goto('/?run=survey&tab=stream&key=verify-f1');
  await expect(view.getByRole('tab', { name: 'Input' })).toBeVisible();
  await expect(view.getByRole('tab', { name: /Sent and received/ })).toHaveCount(0);
});

test("a task's questions are in the same column, each with its answer, and its answers are no notices", async ({ page }) => {
  await page.goto('/?run=asks&tab=stream&key=review-cache');
  await feedReady(page);
  const view = page.locator('ca-task-view');
  const tab = view.getByRole('tab', { name: /Sent and received/ });
  await expect(tab.locator('.badge')).toHaveText('2');
  // Its answer rounds are no corrections, and no attempts of their own.
  await expect(view.locator('.tm-static .tm-state')).toHaveText('Done');
  await expect(view.locator('.runchip')).toHaveCount(1);
  await tab.click();
  await expect(page).toHaveURL(/view=life/);
  // The oldest question first: the flow code's answer, handed to the session that asked.
  const asks = view.locator('.erows tbody tr');
  await expect(asks).toHaveCount(2);
  await expect(asks.first()).toHaveAttribute('data-item', 'ask');
  await expect(asks.nth(1).locator('.l1')).toHaveText('Question #2 {"tests":"tests/test_cache.py::test_eviction"}');
  await expect(asks.nth(1).locator('.l2')).toContainText('"passed":false');
  await expect(asks.nth(1).locator('.l2 .st')).toContainText('✓ handed');
  // The answer's JSON opens under it, formatted, with a button that copies it; and closes again.
  const answer = asks.nth(1).locator('.l2 .jtoggle');
  await answer.click();
  await expect(answer).toHaveAttribute('aria-expanded', 'true');
  await expect(asks.nth(1).locator('.jblock pre')).toContainText('"passed": false,');
  await expect(asks.nth(1).getByRole('button', { name: 'Copy JSON' })).toBeVisible();
  await answer.press('Enter');
  await expect(answer).toHaveAttribute('aria-expanded', 'false');
  await expect(asks.nth(1).locator('.jblock')).toHaveCount(0);
  // No flow call read the questions of the other review: the run answered with no value.
  await page.goto('/?run=asks&tab=stream&key=review-docs&view=life');
  const none = view.locator('.erows tbody tr .l2 .jdim');
  await expect(none).toHaveText('no reader');
  await expect(none).toHaveAttribute('title', 'no_reader');
});
