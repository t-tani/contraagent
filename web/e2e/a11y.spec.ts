// Accessibility over the demo's `docs` run: the tabs are a tab list the keyboard
// moves through, the run picker is a dialog that takes the focus and gives it
// back, rows open from the keyboard, and axe finds no serious or critical
// violation on any tab.
import AxeBuilder from '@axe-core/playwright';
import { expect, test, type Page } from '@playwright/test';
import { feedReady } from './monitor.js';

// axe reads colours: none of them mid-way through a fade or a transition.
test.use({ reducedMotion: 'reduce' });

const params = (page: Page) => Object.fromEntries(new URL(page.url()).searchParams);

/** The element that has the focus, through shadow roots. */
const focused = (page: Page) =>
  page.evaluate(() => {
    let el = document.activeElement;
    while (el?.shadowRoot?.activeElement) el = el.shadowRoot.activeElement;
    return el
      ? {
          tag: el.tagName,
          role: el.getAttribute('role'),
          cls: el.className,
          text: (el.textContent ?? '').trim(),
          active: el.getAttribute('aria-activedescendant'),
        }
      : null;
  });

/** Press Tab until `done` holds for the focused element (at most `n` times). */
async function tabUntil(page: Page, done: (f: Awaited<ReturnType<typeof focused>>) => boolean, n = 40) {
  let at = await focused(page);
  for (let i = 0; i < n && !done(at); i++) {
    await page.keyboard.press('Tab');
    at = await focused(page);
  }
  return at;
}

test('the tabs are a tab list: one selected, the arrow keys move, Enter selects', async ({ page }) => {
  await page.goto('/?run=docs&tab=overview');
  const list = page.getByRole('tablist', { name: 'Views' });
  await expect(list).toBeVisible();
  await expect(list.getByRole('tab', { selected: true })).toHaveAccessibleName(/Overview/);
  await expect(page.getByRole('tabpanel', { name: /Overview/ })).toBeVisible();

  // One tab stop: Tab comes into the list on the selected tab.
  await page.locator('ca-monitor .runbtn').focus();
  const first = await tabUntil(page, (f) => f?.role === 'tab');
  expect(first?.text).toMatch(/Overview/);

  await page.keyboard.press('ArrowRight');
  expect((await focused(page))?.text).toMatch(/Tasks/);
  // The focus moves; the selection does not until Enter.
  await expect(list.getByRole('tab', { selected: true })).toHaveAccessibleName(/Overview/);
  await page.keyboard.press('Enter');
  await expect.poll(() => params(page).tab).toBe('tasks');
  await expect(list.getByRole('tab', { selected: true })).toHaveAccessibleName(/Tasks/);
  await expect(page.getByRole('tabpanel', { name: /Tasks/ })).toBeVisible();

  await page.keyboard.press('End');
  const last = await list.getByRole('tab').last().textContent();
  expect((await focused(page))?.text).toBe(last?.trim());
  await page.keyboard.press('ArrowRight');
  expect((await focused(page))?.text).toMatch(/Overview/);
  await page.keyboard.press('ArrowLeft');
  expect((await focused(page))?.text).toBe(last?.trim());
  await page.keyboard.press('Home');
  expect((await focused(page))?.text).toMatch(/Overview/);
});

test('the run picker is a dialog: it takes the focus, keeps it, and gives it back', async ({ page }) => {
  await page.goto('/?run=docs&tab=overview');
  const button = page.locator('ca-monitor .runbtn');
  await expect(button).toHaveAttribute('aria-expanded', 'false');
  const dialog = page.getByRole('dialog', { name: 'Runs' });
  await expect(dialog).toBeHidden();

  await button.click();
  await expect(dialog).toBeVisible();
  await expect(button).toHaveAttribute('aria-expanded', 'true');
  await expect.poll(async () => (await focused(page))?.role).toBe('combobox');
  // Tab stays in the dialog.
  await page.keyboard.press('Tab');
  expect((await focused(page))?.role).toBe('combobox');
  await page.keyboard.press('Shift+Tab');
  expect((await focused(page))?.role).toBe('combobox');
  // The arrow keys name the active option.
  await page.keyboard.press('ArrowDown');
  const active = (await focused(page))?.active;
  expect(active).toBeTruthy();
  await expect(dialog.getByRole('option', { selected: true })).toHaveCount(1);
  await expect(dialog.locator(`#${active}`)).toHaveAttribute('aria-selected', 'true');

  await page.keyboard.press('Escape');
  await expect(dialog).toBeHidden();
  expect((await focused(page))?.cls).toContain('runbtn');

  // The shortcut opens it too, and a pick gives the focus back.
  await page.keyboard.press('r');
  await expect(dialog).toBeVisible();
  await expect.poll(async () => (await focused(page))?.role).toBe('combobox');
  await page.keyboard.press('ArrowDown');
  await page.keyboard.press('Enter');
  await expect(dialog).toBeHidden();
  expect((await focused(page))?.cls).toContain('runbtn');
});

test('a task’s row in the timeline is reached and opened from the keyboard', async ({ page }) => {
  await page.goto('/?run=docs&tab=overview');
  // The rows are all in once the feed has replayed: the first one stays the first.
  await feedReady(page);
  const name = page.locator('ca-overview ca-waterfall .row.t button.task').first();
  await expect(name).toBeVisible();
  await page.locator('ca-monitor .runbtn').focus();
  await tabUntil(page, (f) => /\btask\b/.test(f?.cls ?? ''), 120);
  await expect(name).toBeFocused();
  // Enter opens the task beside the overview, which stays.
  await page.keyboard.press('Enter');
  await expect.poll(() => params(page).key).toBeTruthy();
  expect(params(page).tab).toBeUndefined();
  await expect(page.locator('ca-monitor aside.taskpane ca-task-view')).toBeVisible();
});

test('a definition is a button the keyboard picks', async ({ page }) => {
  await page.goto('/?run=docs&tab=definitions');
  const items = page.locator('ca-definitions .defitem');
  await expect(items.nth(1)).toBeVisible();
  await items.nth(1).focus();
  await page.keyboard.press('Enter');
  await expect(items.nth(1)).toHaveAttribute('aria-current', 'true');
  expect(params(page).def).toBe((await items.nth(1).locator('b').textContent())?.trim());
});

test('the notices are live regions', async ({ page }) => {
  await page.goto('/?run=docs&tab=overview');
  await expect(page.locator('ca-toasts [role="status"]')).toHaveAttribute('aria-live', 'polite');
  await expect(page.locator('ca-toasts [role="alert"]')).toHaveAttribute('aria-live', 'assertive');
});

for (const tab of ['overview', 'tasks', 'journal', 'outputs', 'definitions', 'procs', 'stream']) {
  test(`axe finds no serious or critical violation: ${tab}`, async ({ page }) => {
    await page.goto(`/?run=docs&tab=${tab}`);
    await expect(page.locator('ca-monitor main > *').first()).toBeVisible();
    await feedReady(page);
    await page.waitForLoadState('networkidle'); // what the view fetches beside the feed
    const { violations } = await new AxeBuilder({ page }).analyze();
    const serious = violations
      .filter((v) => v.impact === 'serious' || v.impact === 'critical')
      .map((v) => `${v.id} (${v.impact}): ${v.nodes.map((n) => n.target.join(' > ')).join(', ')}`);
    expect(serious).toEqual([]);
  });
}

/** The serious and critical violations axe finds on the page as it is. */
async function serious(page: Page): Promise<string[]> {
  const { violations } = await new AxeBuilder({ page }).analyze();
  return violations
    .filter((v) => v.impact === 'serious' || v.impact === 'critical')
    .map((v) => `${v.id} (${v.impact}): ${v.nodes.map((n) => n.target.join(' > ')).join(', ')}`);
}

for (const tab of ['overview', 'tasks', 'stream']) {
  test(`axe finds no serious or critical violation in the light theme: ${tab}`, async ({ page }) => {
    await page.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' });
    await page.goto(`/?run=docs&tab=${tab}`);
    await expect(page.locator('ca-monitor')).toHaveAttribute('data-ca-theme', 'contraagent-light');
    await feedReady(page);
    await page.waitForLoadState('networkidle');
    expect(await serious(page)).toEqual([]);
  });
}

for (const colorScheme of ['dark', 'light'] as const) {
  test(`axe finds no serious or critical violation in what a task sent and received, a JSON value open: ${colorScheme}`, async ({
    page,
  }) => {
    await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' });
    await page.goto('/?run=asks&tab=stream&key=review-cache&view=life');
    await feedReady(page);
    await page.waitForLoadState('networkidle');
    await page.locator('ca-task-view tr[data-item="ask"]').nth(1).locator('.l2 .jtoggle').click();
    await expect(page.locator('ca-task-view .jblock pre')).toBeVisible();
    expect(await serious(page)).toEqual([]);
  });
}

test('axe finds no serious or critical violation with the settings open', async ({ page }) => {
  await page.goto('/?run=docs&tab=overview');
  await feedReady(page);
  await page.locator('ca-settings .trig').click();
  await expect(page.locator('ca-settings').getByRole('dialog')).toBeVisible();
  expect(await serious(page)).toEqual([]);
});

test('the page has one main landmark, and its title names the tab and the run', async ({ page }) => {
  await page.goto('/?run=docs&tab=tasks');
  await feedReady(page);
  await expect(page.getByRole('main')).toHaveCount(1);
  await expect(page).toHaveTitle(/^Tasks, docs, .+ monitor$/);
});

test.describe('forced colours', () => {
  test.use({ forcedColors: 'active' });

  test('a status mark, the selected tab and a chosen option keep their shape', async ({ page }) => {
    await page.goto('/?run=docs&tab=overview&chart=graph');
    await feedReady(page);
    const style = (sel: string, prop: string) =>
      page
        .locator(sel)
        .first()
        .evaluate((e, p) => getComputedStyle(e).getPropertyValue(p), prop);
    // A mark of the graph: a fill of its own, where the page's fills are taken away.
    await expect(page.locator('ca-pipeline-graph .mark').first()).toBeVisible();
    expect(await style('ca-pipeline-graph .mark', 'background-color')).not.toBe('rgba(0, 0, 0, 0)');
    // The selected tab alone has a line under it.
    expect(await style('ca-monitor nav .tab.sel', 'border-bottom-width')).toBe('2px');
    expect(await style('ca-monitor nav .tab:not(.sel)', 'border-bottom-width')).toBe('0px');
    // The run's state in the header: a dot that is drawn.
    expect(await style('ca-monitor header .dot', 'background-color')).not.toBe('rgba(0, 0, 0, 0)');
    // A chosen option of a segmented control has a line around it.
    expect(await style("cae-segmented button[aria-checked='true']", 'outline-style')).toBe('solid');
  });

  test('the timeline keeps its bars, a failed try apart from a done one, the row a name leads to, and the strip under it', async ({
    page,
  }) => {
    await page.goto('/?run=docs&tab=overview');
    await feedReady(page);
    const wf = page.locator('ca-overview ca-waterfall');
    const fill = (sel: string) =>
      wf
        .locator(sel)
        .first()
        .evaluate((e) => getComputedStyle(e).backgroundColor);
    await expect(wf.locator('.row.t .bar').first()).toBeVisible();
    const done = await fill('.row.t .bar:not([data-tone])');
    const failed = await fill('.bar[data-tone="failed"]');
    expect(done).not.toBe('rgba(0, 0, 0, 0)');
    expect(failed).not.toBe('rgba(0, 0, 0, 0)');
    expect(failed).not.toBe(done);
    // The row a name of the quiet line leads to.
    await page.locator('ca-overview .rec button.line').click();
    await page.locator('ca-overview .rec li a').first().click();
    expect(await wf.locator('.row.hit').evaluate((e) => getComputedStyle(e).outlineStyle)).toBe('solid');
    // The strip under the tasks: the tasks that ran in the system's text colour, the limit a line.
    const strip = wf.locator('ca-concurrency');
    expect(await strip.locator('path.run').evaluate((e) => getComputedStyle(e).fill)).not.toMatch(/rgba\(0, 0, 0, 0\)|none/);
    expect(await strip.locator('.cap').evaluate((e) => getComputedStyle(e).borderTopStyle)).toBe('solid');
  });
});
