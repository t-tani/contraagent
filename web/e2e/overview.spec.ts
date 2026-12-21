// The overview over the demo's two generator flows, `docs` (a review loop per
// unit) and `analyse` (three layers of flow calls, a loop inside a loop): its
// pipeline graph, which the switch beside the timeline shows, and the order of
// the page.
import { expect, test, type Locator, type Page } from '@playwright/test';

const graph = (page: Page) => page.locator('ca-pipeline-graph');
const crumbs = (page: Page) => graph(page).locator('.crumbs');
const crumbTexts = async (page: Page) => (await crumbs(page).locator('li').allTextContents()).map((t) => t.replace('›', '').trim());
/** A node's name, or, for a function drawn open, its cluster's name. */
const nodeName = (page: Page, text: string) =>
  graph(page)
    .locator('.node .name, .cluster > .hd .name', { hasText: new RegExp(`^\\s*${text}\\s*$`) })
    .first();
/** The selection's card as the generic graph places it, and its content (the pipeline graph's, in the card's slot). */
const cardOf = (page: Page) => graph(page).locator('[part~="inspector"]');
const inspector = (page: Page) => graph(page).locator('[slot="inspector"]');
/** Into a function's layer: a double click on its node (a click selects it). */
const enter = async (page: Page, text: string) => nodeName(page, text).dblclick();
const params = (page: Page) => Object.fromEntries(new URL(page.url()).searchParams);

const open = async (page: Page, run: string) => {
  await page.goto(`/?run=${run}&tab=overview&chart=graph`);
  await expect(graph(page).locator('.dag').first()).toBeVisible();
};

test.describe('docs: a review loop per unit', () => {
  test.beforeEach(({ page }) => open(page, 'docs'));

  test('opens below the single top node, with the breadcrumb', async ({ page }) => {
    await expect.poll(() => crumbTexts(page)).toEqual(['Pipeline', 'docs']);
    await expect(nodeName(page, 'review_loop')).toBeVisible();
    await expect(nodeName(page, 'report')).toBeVisible();
  });

  test("draws the loop box with its passes, and gamma's 2 passes on its marks", async ({ page }) => {
    await enter(page, 'review_loop');
    const box = graph(page).locator('.cluster');
    await expect(box.locator('> .hd .count')).toHaveText('up to 2 passes');
    await expect(box.locator('> .hd .spread')).toHaveText('1 pass: 4, 2 passes: 1');
    // A mark's badge names itself in its tooltip, not in the legend.
    await expect(box.locator('.mark[data-n="2"]').first()).toHaveAttribute('title', /gamma[\s\S]*\nPasses: 2$/);
    // The return to the next pass: a dotted edge inside the box; the loop's icon names it in its tooltip.
    await expect(graph(page).locator('.edges path.ret')).toHaveCount(1);
    await expect(box.locator('> .hd .name .tip-ic')).toHaveAttribute('title', 'Next pass');
    await expect(graph(page).locator('.legend')).not.toContainText(/next pass|Passes/i);
  });

  test("shows the loop's passes as units by node and pass, and Escape goes back to the box", async ({ page }) => {
    await enter(page, 'review_loop');
    await graph(page).locator('.cluster > .hd .name').dblclick();
    await expect
      .poll(() => crumbTexts(page))
      .toEqual(['Pipeline', 'docs', 'review_loop', expect.stringMatching(/^Loop at tasks\.py:\d+$/)]);
    const matrix = graph(page).locator('table.matrix');
    await expect(matrix.locator('thead th.group')).toHaveText(['Pass 1', 'Pass 2']);
    await expect(matrix.locator('tbody th')).toHaveText(['alpha', 'beta', 'gamma', 'delta', 'epsilon']);
    const gamma = matrix.locator('tbody tr', { hasText: 'gamma' });
    await expect(gamma.locator('.mark')).toHaveCount(5);
    await expect(matrix.locator('tbody tr', { hasText: 'alpha' }).locator('.mark')).toHaveCount(2);
    // Sorted by passes, gamma comes first.
    await graph(page).locator('select').selectOption('passes');
    await expect(matrix.locator('tbody th').first()).toHaveText('gamma');
    // Keyboard: the arrow keys move between marks; Escape goes up, back to the loop box.
    await matrix.locator('.mark[tabindex="0"]').focus();
    await page.keyboard.press('ArrowRight');
    await expect(matrix.locator('.mark[data-r="0"][data-c="1"]')).toBeFocused();
    // The focused mark is selected: Escape clears the selection, then goes up.
    await expect.poll(() => params(page).sel).toBeTruthy();
    await page.keyboard.press('Escape');
    await expect.poll(() => params(page).sel).toBeUndefined();
    await page.keyboard.press('Escape');
    await expect.poll(() => crumbTexts(page)).toEqual(['Pipeline', 'docs', 'review_loop']);
    await expect(graph(page).locator('.cluster > .hd .name')).toBeFocused();
  });

  test('draws given outputs solid and creations after a result dashed, each named in the legend and the card', async ({ page }) => {
    await enter(page, 'review_loop');
    await expect(graph(page).locator('.edges path.solid').first()).toBeAttached();
    await expect(graph(page).locator('.edges path.dashed').first()).toBeAttached();
    await expect(graph(page).locator('.legend')).toContainText('given output');
    await expect(graph(page).locator('.legend')).toContainText('created after result');
    await nodeName(page, 'review').click();
    await expect(inspector(page)).toContainText('Given output of');
    // Hovering a unit's mark lights its own tasks. In the review loop no other unit's task is
    // joined to alpha's: every unit's score is equal, and a review is given only its own unit's
    // (the outputs that reached its flow call), so no mark is ringed in the style of a link.
    const prepare = graph(page).locator('.node', { has: page.locator('.name', { hasText: 'prepare' }) });
    await prepare.locator('.mark[title*="alpha"]').hover();
    await expect(graph(page).locator('.dag.hl .mark.on').first()).toBeAttached();
    await expect(graph(page).locator('.dag.hl .mark.on[data-link]')).toHaveCount(0);
  });

  test('Shift and an arrow key follow an edge on the same unit', async ({ page }) => {
    await enter(page, 'review_loop');
    const prepare = graph(page).locator('.node', { has: page.locator('.name', { hasText: 'prepare' }) });
    await prepare.locator('.mark[title*="gamma"]').focus();
    await page.keyboard.press('Shift+ArrowRight');
    const summarize = graph(page).locator('.node', { has: page.locator('.name', { hasText: 'summarize' }) });
    await expect(summarize.locator('.mark[title*="gamma"]')).toBeFocused();
    await page.keyboard.press('Shift+ArrowLeft');
    await expect(prepare.locator('.mark[title*="gamma"]')).toBeFocused();
  });

  test('the table is a second view in the same frame: the frame, its height and the switch stay; a row shows its status and is selected', async ({
    page,
  }) => {
    await enter(page, 'review_loop');
    const frame = graph(page).locator('.main > .frame');
    const views = graph(page).locator('.views');
    // The click on Table scrolls the switch into view first: measure both views from there.
    await views.scrollIntoViewIfNeeded();
    const before = { frame: (await frame.boundingBox())!, views: (await views.boundingBox())! };
    await expect(views.getByRole('radio', { name: 'Graph' })).toHaveAttribute('aria-checked', 'true');
    await views.getByRole('radio', { name: 'Table' }).click();
    await expect(views.getByRole('radio', { name: 'Table' })).toHaveAttribute('aria-checked', 'true');
    const table = frame.locator('table.list');
    await expect(table).toBeVisible();
    const after = { frame: (await frame.boundingBox())!, views: (await views.boundingBox())! };
    for (const k of ['x', 'y', 'width', 'height'] as const) {
      expect(Math.abs(after.frame[k] - before.frame[k])).toBeLessThan(1);
      expect(Math.abs(after.views[k] - before.views[k])).toBeLessThan(1);
    }
    // The zoom controls belong to the graph.
    await expect(graph(page).locator('.tools button', { hasText: 'Show all' })).toHaveCount(0);
    // A row's status: done of all, then only the states the node has.
    const row = (name: string) => table.locator('tbody tr', { has: page.locator('.name', { hasText: name }) });
    await expect(row('prepare').locator('.st .n')).toHaveText('5/6');
    await expect(row('prepare').locator('.st .err')).toHaveText('1 failed');
    // zeta's review loop ends at its failed prepare: its summary is never created.
    await expect(row('summarize').locator('.st .n')).toHaveText('5/5');
    await expect(row('summarize').locator('.st .warn')).toHaveCount(0);
    await expect(row('score').locator('.st .warn')).toHaveText('1 partly done'); // epsilon's word counter is unavailable
    await expect(table.locator('thead th')).toHaveText(['Kind', 'Status', 'Given output of', 'Created after', 'Later tasks']);
    // A click on a row selects it, with the node's card beside it.
    await row('summarize').locator('td').first().click();
    await expect(row('summarize')).toHaveClass(/sel/);
    await expect(inspector(page).locator('h4')).toHaveText(/summarize$/);
    await expect.poll(() => params(page).sel).toBe('kind:summarize');
    // Back to the graph: the same node is selected there.
    await views.getByRole('radio', { name: 'Graph' }).click();
    await expect(graph(page).locator('.node.sel .name')).toHaveText('summarize');
    expect(Math.abs((await views.boundingBox())!.x - before.views.x)).toBeLessThan(1);
  });

  test("a loop's passes narrower than the frame are in its middle, and Graph shows the loop's box in its layer", async ({ page }) => {
    await enter(page, 'review_loop');
    const views = graph(page).locator('.views');
    const at = (await views.boundingBox())!;
    await graph(page).locator('.cluster > .hd .name').dblclick();
    const frame = graph(page).locator('.main > .frame');
    const block = frame.locator('.mxblock');
    await expect(block.locator('table.matrix')).toBeVisible();
    const f = (await frame.boundingBox())!;
    const b = (await block.boundingBox())!;
    expect(b.width).toBeLessThan(f.width - 100);
    expect(Math.abs(b.x + b.width / 2 - (f.x + f.width / 2))).toBeLessThan(3);
    // The line above the passes is as wide as they are: the sort ends at their right edge.
    const sort = (await block.locator('.mxbar select').boundingBox())!;
    const mx = (await block.locator('.mx').boundingBox())!;
    expect(Math.abs(sort.x + sort.width - (mx.x + mx.width))).toBeLessThan(2);
    // The switch is where it was, Table pressed.
    expect(Math.abs((await views.boundingBox())!.x - at.x)).toBeLessThan(1);
    await expect(views.getByRole('radio', { name: 'Table' })).toHaveAttribute('aria-checked', 'true');
    await views.getByRole('radio', { name: 'Graph' }).click();
    await expect.poll(() => crumbTexts(page)).toEqual(['Pipeline', 'docs', 'review_loop']);
    await expect(graph(page).locator('.cluster.sel')).toHaveCount(1);
    await expect(inspector(page).locator('h4')).toHaveText(/Loop at tasks\.py:\d+$/);
  });
});

test.describe('analyse: nested flow calls and loops', () => {
  test.beforeEach(({ page }) => open(page, 'analyse'));

  test('shows the forecast from the earlier run of the same flow, on the graph and above it', async ({ page }) => {
    // analyse-before ran over one more bundle: its tasks are expected and not created.
    const note = graph(page).locator('.forecast');
    await expect(note).toContainText(/^Forecast: \d+ more tasks/);
    await expect(note).toHaveAttribute('title', /analyse-before/);
    await expect(graph(page).locator('.node .expected').first()).toHaveText(/^\+\d+$/);
  });

  test('drills down three layers of flow calls with the breadcrumb, and back up', async ({ page }) => {
    await expect.poll(() => crumbTexts(page)).toEqual(['Pipeline', 'analyse']);
    await enter(page, 'analyse_bundle');
    await expect.poll(() => crumbTexts(page)).toEqual(['Pipeline', 'analyse', 'analyse_bundle']);
    await enter(page, 'analyse_file');
    await expect.poll(() => crumbTexts(page)).toEqual(['Pipeline', 'analyse', 'analyse_bundle', 'analyse_file']);
    await expect(nodeName(page, 'parse_csv')).toBeVisible();
    await expect(nodeName(page, 'parse_json')).toBeVisible();
    await crumbs(page).locator('button', { hasText: 'analyse_bundle' }).click();
    await expect(crumbs(page).locator('[aria-current]')).toHaveText('analyse_bundle');
  });

  test('draws a loop inside a loop as nested boxes', async ({ page }) => {
    await enter(page, 'analyse_bundle');
    await enter(page, 'analyse_file');
    await expect(graph(page).locator('.cluster')).toHaveCount(2);
    await expect(graph(page).locator('.cluster .cluster')).toHaveCount(1);
    await expect(graph(page).locator('.cluster .cluster .node .name', { hasText: 'verify' })).toBeVisible();
    await expect(graph(page).locator('.cluster .cluster .node .name', { hasText: 'propose' })).toHaveCount(0);
  });

  test('shows the inner loop within each pass of the outer one, a breadcrumb level below it', async ({ page }) => {
    await enter(page, 'analyse_bundle');
    await enter(page, 'analyse_file');
    await expect(graph(page).locator('.cluster .cluster .hd .spread')).toHaveText('1 pass: 7, 2 passes: 1');
    await graph(page).locator('.cluster .cluster > .hd .name').dblclick();
    // Each loop is named by where it is: the outer one and the one inside it are told apart.
    await expect
      .poll(() => crumbTexts(page))
      .toEqual(['Pipeline', 'analyse', 'analyse_bundle', 'analyse_file', 'Loop at flow.py:162', 'Loop at flow.py:165']);
    const matrix = graph(page).locator('table.matrix');
    // Each column names its node, after the mark of who runs it.
    await expect(matrix.locator('thead th.nh')).toHaveText([/verify$/, /refine$/, /verify$/]);
    await expect(matrix.locator('thead th.nh').first()).toHaveAttribute('aria-label', 'verify, Python task');
    await expect(matrix.locator('tbody tr', { hasText: 'east-0-id' }).locator('.mark')).toHaveCount(3);
    // The outer loop's passes: its own node, then the nested loop's passes inside each pass.
    await crumbs(page).locator('button', { hasText: 'Loop at flow.py:162' }).click();
    await expect(matrix.locator('thead th.group').first()).toHaveText('Pass 1');
    await expect(matrix.locator('thead th.group.code')).toHaveCount(2);
    await expect(matrix.locator('thead th.nh').first()).toHaveText(/propose$/);
  });
});

test.describe('docs: selecting, and where a selection leads', () => {
  test.beforeEach(({ page }) => open(page, 'docs'));

  test('a click selects a mark; the inspector shows it and links to its task detail', async ({ page }) => {
    await enter(page, 'review_loop');
    // No selection, no card: the graph has the panel's whole width.
    await expect(cardOf(page)).toHaveCount(0);
    const prepare = graph(page).locator('.node', { has: page.locator('.name', { hasText: 'prepare' }) });
    await prepare.locator('.mark[title*="zeta"]').click();
    await expect(prepare.locator('.mark.sel')).toHaveCount(1);
    await expect(inspector(page).locator('h4')).toHaveText('prepare · zeta');
    await expect(inspector(page).locator('dd').first()).toHaveText('failed');
    await expect.poll(() => params(page).sel).toBe('kind:prepare#zeta');
    // A reload keeps the selection.
    await page.reload();
    await expect(inspector(page).locator('h4')).toHaveText('prepare · zeta');
    // Its task opens beside the overview.
    await inspector(page).locator('.go', { hasText: 'Task detail' }).click();
    await expect.poll(() => params(page)).toMatchObject({ key: 'python:prepare-zeta', view: 'output' });
    expect(params(page).tab).toBeUndefined();
  });

  test('a function node: a click selects it, its link opens its layer; a kind node links to its tasks', async ({ page }) => {
    await nodeName(page, 'review_loop').click();
    await expect.poll(() => crumbTexts(page)).toEqual(['Pipeline', 'docs']);
    await expect(inspector(page)).toContainText('Function');
    await inspector(page).locator('.go', { hasText: 'Inside review_loop' }).click();
    await expect.poll(() => crumbTexts(page)).toEqual(['Pipeline', 'docs', 'review_loop']);
    // Who runs a kind's tasks: prepare is Python, summarize an agent.
    const prepare = graph(page).locator('.node', { has: page.locator('.name', { hasText: 'prepare' }) });
    const summarize = graph(page).locator('.node', { has: page.locator('.name', { hasText: 'summarize' }) });
    await expect(prepare.locator('.hd .lambda-ic')).toHaveCount(1);
    await expect(summarize.locator('.hd .prompt-ic')).toHaveCount(1);
    await expect(summarize).toHaveAttribute('aria-label', /Agent task/);
    await summarize.locator('.name').click();
    await expect(inspector(page)).toContainText('Agent task');
    await inspector(page).locator('.go', { hasText: 'Tasks of summarize' }).click();
    await expect.poll(() => params(page)).toMatchObject({ tab: 'tasks', kind: 'summarize' });
  });

  test('a double click follows the first link: a mark to its task, a loop box to its passes', async ({ page }) => {
    await enter(page, 'review_loop');
    await graph(page).locator('.cluster > .hd').dblclick();
    await expect
      .poll(() => crumbTexts(page))
      .toEqual(['Pipeline', 'docs', 'review_loop', expect.stringMatching(/^Loop at tasks\.py:\d+$/)]);
    await page.goBack();
    // The loop box is selected again; its card may cover a mark: close it.
    await inspector(page).locator('.switch', { hasText: 'Clear selection' }).click();
    await expect(cardOf(page)).toHaveCount(0);
    const summarize = graph(page).locator('.node', { has: page.locator('.name', { hasText: 'summarize' }) });
    await summarize.locator('.mark[title*="alpha"]').dblclick();
    await expect.poll(() => params(page)).toMatchObject({ key: 'summarize-alpha' });
  });

  test('keyboard: the focus selects, Enter follows, Escape clears the selection, then goes up', async ({ page }) => {
    // review_loop is drawn open: its cluster's name, named by its place.
    await nodeName(page, 'review_loop').focus();
    await expect
      .poll(() => params(page).sel)
      .toBe('fx::contraagent.docs.examples.demo.tasks.docs/flow:contraagent.docs.examples.demo.tasks.review_loop');
    await page.keyboard.press('Enter');
    await expect.poll(() => crumbTexts(page)).toEqual(['Pipeline', 'docs', 'review_loop']);
    const prepare = graph(page).locator('.node', { has: page.locator('.name', { hasText: 'prepare' }) });
    await prepare.locator('.mark[tabindex="0"]').focus();
    await page.keyboard.press('ArrowRight');
    await expect(inspector(page).locator('h4')).toHaveText('prepare · beta');
    await page.keyboard.press('Escape');
    await expect.poll(() => params(page).sel).toBeUndefined();
    await expect(cardOf(page)).toHaveCount(0);
    await page.keyboard.press('Escape');
    await expect.poll(() => crumbTexts(page)).toEqual(['Pipeline', 'docs']);
  });
});

test.describe('the selection’s card', () => {
  test.beforeEach(({ page }) => open(page, 'docs'));

  const box = async (l: ReturnType<Page['locator']>) => (await l.boundingBox())!;
  const gap = (a: { x: number; y: number; width: number; height: number }, b: typeof a) =>
    Math.max(0, b.x - (a.x + a.width), a.x - (b.x + b.width), b.y - (a.y + a.height), a.y - (b.y + b.height));
  const inside = (a: { x: number; y: number; width: number; height: number }, f: typeof a) =>
    a.x >= f.x - 1 && a.y >= f.y - 1 && a.x + a.width <= f.x + f.width + 1 && a.y + a.height <= f.y + f.height + 1;

  test('sits next to the selected mark, inside the frame, and keeps clear of its node', async ({ page }) => {
    await enter(page, 'review_loop');
    const prepare = graph(page).locator('.node', { has: page.locator('.name', { hasText: 'prepare' }) });
    await prepare.locator('.mark[title*="zeta"]').click();
    const card = cardOf(page);
    await expect(card).toBeVisible();
    await expect(card).toHaveAttribute('data-side', 'right');
    const c = await box(card);
    expect(gap(await box(prepare), c)).toBeLessThan(40);
    expect(gap(await box(prepare), c)).toBeGreaterThan(0);
    expect(inside(c, await box(graph(page).locator('.frame')))).toBe(true);
    // The selected mark is described by the card.
    await expect(prepare.locator('.mark.sel')).toHaveAttribute('aria-describedby', 'insp');
  });

  test('flips to the left of a node at the frame’s right edge, and stays in the frame', async ({ page }) => {
    await enter(page, 'review_loop');
    const last = graph(page).locator('.node', { has: page.locator('.name', { hasText: 'write_note' }) });
    await last.locator('.name').click();
    const card = cardOf(page);
    await expect(card).toHaveAttribute('data-side', 'left');
    const c = await box(card);
    expect(gap(await box(last), c)).toBeLessThan(40);
    expect(inside(c, await box(graph(page).locator('.frame')))).toBe(true);
  });

  test('follows a pan, and hides while the item is out of the frame', async ({ page }) => {
    await nodeName(page, 'report').click();
    const card = cardOf(page);
    await expect(card).toBeVisible();
    const report = graph(page).locator('.node', { has: page.locator('.name', { hasText: 'report' }) });
    // The overview's cards above put the frame's lower edge below the window: the drags below start
    // inside the frame only once it is scrolled into view (a press outside the window reaches nothing).
    const frame = graph(page).locator('.frame');
    await frame.evaluate((e) => e.scrollIntoView({ block: 'center' }));
    // Measured once it has faded in (it scales from 96%) and the scroll has moved it.
    await card.evaluate((e) => Promise.all(e.getAnimations().map((a) => a.finished)));
    const f = await box(frame);
    expect(f.y + f.height).toBeLessThanOrEqual(page.viewportSize()!.height);
    const offset = async () => Math.round((await box(card)).x - (await box(report)).x);
    const before = await offset();
    const nodeX = (await box(report)).x;
    // Drag the graph 60px left: the card moves with it.
    await page.mouse.move(f.x + 40, f.y + f.height - 20);
    await page.mouse.down();
    await page.mouse.move(f.x - 20, f.y + f.height - 20, { steps: 5 });
    await page.mouse.up();
    await expect.poll(async () => Math.round((await box(report)).x - nodeX)).toBe(-60);
    await expect.poll(async () => Math.abs((await offset()) - before)).toBeLessThanOrEqual(1);
    // Far out of the frame: hidden; Show all brings it back.
    await page.mouse.move(f.x + 40, f.y + f.height - 20);
    await page.mouse.down();
    await page.mouse.move(f.x + f.width + 400, f.y + f.height - 20, { steps: 5 });
    await page.mouse.up();
    await expect(card).toBeHidden();
    await graph(page).locator('.tools button', { hasText: 'Show all' }).click();
    await expect(card).toBeVisible();
  });

  test('Tab from the selected item reaches the card; Escape closes it and keeps the focus on the item', async ({ page }) => {
    await nodeName(page, 'review_loop').focus();
    await expect(cardOf(page)).toBeVisible();
    await expect(nodeName(page, 'review_loop')).toBeFocused();
    await expect(graph(page).locator('[role="status"]')).toContainText('review_loop');
    await page.keyboard.press('Tab');
    await expect(inspector(page).locator('.go', { hasText: 'Inside review_loop' })).toBeFocused();
    await page.keyboard.press('Shift+Tab');
    await expect(nodeName(page, 'review_loop')).toBeFocused();
    await page.keyboard.press('Tab');
    await page.keyboard.press('Escape');
    await expect(cardOf(page)).toHaveCount(0);
    await expect(nodeName(page, 'review_loop')).toBeFocused();
  });

  test('on a narrow screen, docks under the frame as a sheet that names the item', async ({ page }) => {
    await page.setViewportSize({ width: 600, height: 800 });
    await open(page, 'docs');
    await enter(page, 'review_loop');
    const prepare = graph(page).locator('.node', { has: page.locator('.name', { hasText: 'prepare' }) });
    const zeta = prepare.locator('.mark[title*="zeta"]');
    // The narrow frame lays the layer out top to bottom and the sheet of the node entered is docked at the
    // bottom, so what lies over the mark changes while the layout settles: the mark gets the click itself.
    await zeta.evaluate((el) => el.scrollIntoView({ block: 'center' }));
    await zeta.evaluate((el: HTMLElement) => el.click());
    const card = cardOf(page);
    await expect(card).toHaveClass(/sheet/);
    await expect(inspector(page).locator('h4')).toHaveText('prepare · zeta');
    await expect(card).toBeInViewport();
    await expect(prepare.locator('.mark.sel')).toBeInViewport();
  });
});

test.describe('a layer the run does not have', () => {
  test('opens the first layer, names the layer, and sets the URL right', async ({ page }) => {
    await page.goto('/?run=docs&tab=overview&chart=graph&layer=flows.gone');
    await expect(graph(page).locator('.missing')).toHaveText('No layer flows.gone in this run');
    await expect.poll(() => crumbTexts(page)).toEqual(['Pipeline', 'docs']);
    await expect.poll(() => params(page).layer).toBeUndefined();
    // Going elsewhere forgets it.
    await enter(page, 'review_loop');
    await expect(graph(page).locator('.missing')).toHaveCount(0);
  });

  test('opens a function named by its qualified name alone, when the run reaches it one way', async ({ page }) => {
    await page.goto('/?run=analyse&tab=overview&chart=graph&layer=contraagent.docs.examples.analysis.flow.analyse_file');
    await expect.poll(() => crumbTexts(page)).toEqual(['Pipeline', 'analyse', 'analyse_bundle', 'analyse_file']);
    await expect(graph(page).locator('.missing')).toHaveCount(0);
    await expect.poll(() => params(page).layer).toContain('analyse_bundle');
  });
});

test.describe('colour means status', () => {
  test('the figures stay in the text’s colour though a task failed; what went wrong is red', async ({ page }) => {
    await page.goto('/?run=docs');
    const figs = page.locator('ca-overview .figs');
    await expect(figs).toBeVisible();
    const colour = (l: Locator) => l.evaluate((e) => getComputedStyle(e).color);
    const text = await colour(page.locator('ca-overview section.head'));
    for (const b of await figs.locator('.fig dd b').all()) expect(await colour(b)).toBe(text);
    // The failure's status word is red; its cause and its links are text until the pointer is on a link.
    await page.locator('ca-overview .prob button.line').first().click();
    const card = page.locator('ca-overview .case');
    expect(await colour(card.locator('.jstop').first())).not.toBe(text);
    expect(await colour(card.locator('.cause'))).toBe(text);
    const link = card.locator('.acts a.lnk').first();
    const plain = await colour(link);
    await link.hover();
    await expect.poll(() => colour(link)).not.toBe(plain);
    // A failed try is a red bar; a done one is not.
    const bar = (sel: string) =>
      page
        .locator(`ca-waterfall ${sel}`)
        .first()
        .evaluate((e) => getComputedStyle(e).backgroundColor);
    expect(await bar('.bar[data-tone="failed"]')).not.toBe(await bar('.row.t .bar:not([data-tone])'));
    // A tab's count is a total too.
    const badge = page.getByRole('tab', { name: /History/ }).locator('.badge');
    await expect(badge).not.toHaveAttribute('data-tone');
  });
});

test.describe('functions drawn open: the whole flow in one drawing', () => {
  const exact = (name: string) => new RegExp(`^\\s*${name}\\s*$`);
  const cluster = (page: Page, name: string) =>
    graph(page)
      .locator('.cluster', { has: page.locator(':scope > .hd .name', { hasText: exact(name) }) })
      .first();
  const fnNode = (page: Page, name: string) =>
    graph(page)
      .locator('.node', { has: page.locator('.name', { hasText: exact(name) }) })
      .first();

  test('a function with agent tasks and a failure opens on its own: its kinds are drawn without going in', async ({ page }) => {
    await open(page, 'docs');
    await expect.poll(() => crumbTexts(page)).toEqual(['Pipeline', 'docs']);
    await expect(cluster(page, 'review_loop')).toBeVisible();
    await expect(cluster(page, 'review_loop').locator('.node .name', { hasText: 'prepare' })).toBeVisible();
    await expect(cluster(page, 'review_loop').locator('.cluster > .hd .count')).toHaveText('up to 2 passes');
    // The node outside it waits for what is inside it.
    await expect(fnNode(page, 'report')).toBeVisible();
  });

  test('its control hides inside and shows inside again, keeps the focus, and is kept across a reload', async ({ page }) => {
    await open(page, 'docs');
    const hide = cluster(page, 'review_loop').locator(':scope > .cue .tog');
    await expect(hide).toHaveAttribute('aria-expanded', 'true');
    await expect(hide).toHaveAttribute('aria-label', 'Hide inside: review_loop');
    await hide.click();
    const show = fnNode(page, 'review_loop').locator('.tog');
    await expect(show).toHaveAttribute('aria-expanded', 'false');
    await expect(show).toBeFocused();
    await expect(cluster(page, 'review_loop')).toHaveCount(0);
    await page.reload();
    await expect(fnNode(page, 'review_loop').locator('.tog')).toHaveAttribute('aria-expanded', 'false');
    // By keyboard: Enter on the control shows inside again.
    await fnNode(page, 'review_loop').locator('.tog').focus();
    await page.keyboard.press('Enter');
    await expect(cluster(page, 'review_loop')).toBeVisible();
    await expect(cluster(page, 'review_loop').locator(':scope > .cue .tog')).toBeFocused();
  });

  test('a chain of single functions is one box named by its path; a part of the name goes to its layer', async ({ page }) => {
    await open(page, 'analyse');
    const chain = graph(page)
      .locator('.cluster', { has: page.locator(':scope > .hd .part', { hasText: 'analyse_file' }) })
      .first();
    await expect(chain.locator(':scope > .hd .name')).toHaveText('analyse_bundle');
    await expect(chain.locator('.node .name', { hasText: 'parse_csv' })).toBeVisible();
    await chain.locator(':scope > .hd .part', { hasText: 'analyse_file' }).click();
    await expect.poll(() => crumbTexts(page)).toEqual(['Pipeline', 'analyse', 'analyse_bundle', 'analyse_file']);
  });

  test('"Hide all inside" draws every function closed; pressed again, the graph chooses again', async ({ page }) => {
    await open(page, 'docs');
    const hideAll = graph(page).locator('.opens button', { hasText: 'Hide all inside' });
    await hideAll.click();
    await expect(hideAll).toHaveAttribute('aria-pressed', 'true');
    await expect(fnNode(page, 'review_loop')).toBeVisible();
    await expect(graph(page).locator('.cluster')).toHaveCount(0);
    await hideAll.click();
    await expect(hideAll).toHaveAttribute('aria-pressed', 'false');
    await expect(cluster(page, 'review_loop')).toBeVisible();
  });

  test('the outline: beside a wide graph, a click selects in the graph, Enter goes in, the layer shown is current', async ({ page }) => {
    await page.setViewportSize({ width: 1800, height: 900 });
    await open(page, 'analyse');
    const outline = graph(page).locator('nav.outline');
    await expect(outline).toBeVisible();
    const item = outline.locator('.oname', { hasText: 'analyse_bundle › analyse_file' });
    await expect(item).toBeVisible();
    await item.click();
    await expect.poll(() => params(page).sel ?? '').toMatch(/^fx::.*analyse_bundle$/);
    await expect(graph(page).locator('.cluster.sel')).toHaveCount(1);
    await item.focus();
    await page.keyboard.press('Enter');
    // A chain goes into its last function.
    await expect.poll(() => crumbTexts(page)).toEqual(['Pipeline', 'analyse', 'analyse_bundle', 'analyse_file']);
    await expect(outline.locator('[aria-current="location"]')).toHaveCount(1);
  });

  test('on a narrower frame the outline starts closed; the toolbar’s control opens it beside the frame and closes it', async ({ page }) => {
    await open(page, 'analyse');
    const toggle = graph(page).getByRole('button', { name: 'Show outline of the flow' });
    await expect(toggle).toHaveAttribute('aria-expanded', 'false');
    await expect(graph(page).locator('nav.outline')).toHaveCount(0);
    const frame = graph(page).locator('.main > .frame');
    const wide = (await frame.boundingBox())!;
    await toggle.click();
    const outline = graph(page).locator('nav.outline');
    await expect(outline.locator('.oname').first()).toBeVisible();
    // A column at the frame's start, inside the canvas: the frame gives it its room.
    const o = (await outline.boundingBox())!;
    const f = (await frame.boundingBox())!;
    expect(o.x + o.width).toBeLessThanOrEqual(f.x + 1);
    expect(f.width).toBeLessThan(wide.width - 150);
    const hide = graph(page).getByRole('button', { name: 'Hide outline of the flow' });
    await expect(hide).toHaveAttribute('aria-expanded', 'true');
    await hide.click();
    await expect(graph(page).locator('nav.outline')).toHaveCount(0);
  });
});

test.describe('the overview’s order', () => {
  const box = async (l: Locator) => (await l.boundingBox())!;
  const bottom = (b: { y: number; height: number }) => b.y + b.height;
  const waterfall = (page: Page) => page.locator('ca-overview ca-waterfall');

  test('the run’s state and its figures head the page, the problems follow, and the timeline starts in the first screen', async ({
    page,
  }) => {
    await page.setViewportSize({ width: 1440, height: 900 });
    await page.goto('/?run=docs');
    const head = await box(page.locator('ca-overview section.head'));
    const probs = await box(page.locator('ca-overview .probs'));
    const flow = await box(page.locator('ca-overview .flow'));
    // The state on one line, the figures in one line under it.
    expect(head.height).toBeLessThanOrEqual(120);
    expect(bottom(head)).toBeLessThanOrEqual(probs.y + 1);
    expect(bottom(probs)).toBeLessThanOrEqual(flow.y + 1);
    await expect(waterfall(page).locator('.row.k').first()).toBeVisible();
    expect((await box(waterfall(page).locator('.row.k').first())).y).toBeLessThan(900);
  });

  test('every problem is a line, which opens as its case and says its cause once; its row says only its status', async ({ page }) => {
    await page.goto('/?run=docs');
    const probs = page.locator('ca-overview .prob');
    await expect(probs).toHaveCount(2);
    await expect(page.locator('ca-overview .case')).toHaveCount(0);
    await probs.nth(0).locator('button.line').click();
    await expect(probs.nth(0).locator('button.line')).toHaveAttribute('aria-expanded', 'true');
    await expect(probs.nth(0).locator('.case .cause')).toHaveText("ValueError: zeta's input is malformed");
    await expect(probs.nth(0).locator('.case .eff')).toContainText('This failure stopped review_loop at');
    await expect(probs.nth(1).locator('.case')).toHaveCount(0);
    // The cause is on the page once; two problems that ended differently need no numbers.
    await expect(page.locator('ca-overview').getByText("ValueError: zeta's input is malformed")).toHaveCount(1);
    await expect(waterfall(page).locator('.row.t[data-key="python:prepare-zeta"] .note')).toHaveCount(0);
    await expect(waterfall(page).locator('.row.t[data-key="python:prepare-zeta"] .jstop')).toHaveText(/failed/);
    await expect(page.locator('ca-overview button.no')).toHaveCount(0);
    // The source around the line it raised on, marked; a control shows every line.
    const code = probs.nth(0).locator('cae-code');
    await expect(code.locator('.ln')).toHaveCount(3);
    await expect(code.locator('.ln[data-mark]')).toContainText('raise ValueError');
    await probs.nth(0).locator('button.more-src').click();
    await expect.poll(() => code.locator('.ln').count()).toBeGreaterThan(3);
  });

  test('on a phone, the first failure is its line of cause and place, and the timeline starts on the first screen', async ({ page }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    await page.goto('/?run=docs');
    const first = page.locator('ca-overview .prob').first();
    await expect(first.locator('button.line')).toHaveAttribute('aria-expanded', 'false');
    await expect(first.locator('.why')).toContainText("zeta's input is malformed");
    await expect(first.locator('.why .at')).toHaveText(/^tasks\.py:\d+$/);
    await expect(waterfall(page).locator('.row.k').first()).toBeVisible();
    expect((await box(waterfall(page).locator('.row.k').first())).y).toBeLessThan(844);
    await first.locator('button.line').click();
    await expect(first.locator('.case .cause')).toBeVisible();
  });

  test('under the tasks, one strip of the tasks running at once on their axis; the arrow keys read a moment', async ({ page }) => {
    await page.setViewportSize({ width: 1440, height: 900 });
    await page.goto('/?run=docs');
    const strip = waterfall(page).locator('ca-concurrency');
    await expect(strip.locator('.lane')).toHaveCount(1);
    await expect(strip.locator('.lane .nm')).toHaveText(/^Running at once\s+Peak \d+ of \d+$/);
    // The strip's track is the timeline's: the same left and right edges as a task's bars.
    const track = await box(strip.locator('.tr'));
    const row = await box(waterfall(page).locator('.row.k .tr').first());
    expect(Math.abs(track.x - row.x)).toBeLessThan(1);
    expect(Math.abs(track.width - row.width)).toBeLessThan(1);
    const slider = strip.getByRole('slider');
    await slider.focus();
    await expect(slider).toHaveAttribute('aria-valuetext', /\d+ of \d+ running/);
    const before = await slider.getAttribute('aria-valuenow');
    await page.keyboard.press('End');
    await expect.poll(() => slider.getAttribute('aria-valuenow')).not.toBe(before);
    await expect(strip.locator('.tip')).toBeVisible();
    // The moment read is a line through every row of the timeline, its time since the start at its top.
    const guide = waterfall(page).locator('.guide');
    await expect(guide.locator('b')).toHaveText(/^\d+(\.\d)?s$|^\d+m \d\ds$/);
    const wf = await box(waterfall(page).locator('.wf'));
    const line = await box(guide);
    expect(line.height).toBeGreaterThan(wf.height - 4);
    await page.keyboard.press('Escape');
    await expect(strip.locator('.tip')).toHaveCount(0);
    await expect(guide).toHaveCount(0);
  });

  test('every task is a row under its kind; the keyboard folds a kind’s quiet tasks into its row, and a reload keeps it', async ({
    page,
  }) => {
    await page.goto('/?run=analyse');
    const fold = waterfall(page).locator('.row.k button.fold').first();
    await expect(fold).toHaveAttribute('aria-expanded', 'true');
    const rows = waterfall(page).locator('.row.t');
    const before = await rows.count();
    await fold.focus();
    await page.keyboard.press('Enter');
    await expect(fold).toHaveAttribute('aria-expanded', 'false');
    await expect.poll(() => rows.count()).toBeLessThan(before);
    // the page's history entry keeps it (written a moment after)
    await expect.poll(() => page.evaluate(() => JSON.stringify(history.state))).toContain('flipped');
    await page.reload();
    await expect(waterfall(page).locator('.row.k button.fold').first()).toHaveAttribute('aria-expanded', 'false');
    // A task's name opens it beside the timeline.
    await rows.first().locator('button.task').focus();
    await page.keyboard.press('Enter');
    await expect.poll(() => params(page).key).toBeTruthy();
  });

  test('with nothing wrong, no line of problems, and the figures in one row beside the state', async ({ page }) => {
    await page.setViewportSize({ width: 1440, height: 900 });
    await page.goto('/?run=analyse');
    await expect(page.locator('ca-overview .figs')).toBeVisible();
    await expect(page.locator('ca-overview .probs')).toHaveCount(0);
    // At most four figures; the header names the run and its state, no figure of its own.
    const figs = page.locator('ca-overview .figs .fig');
    expect(await figs.count()).toBeLessThanOrEqual(4);
    await expect(page.locator('header .runbtn .rs')).toHaveText('ended');
    // One row of cells, the state's first, each figure its label over its value: not two rows of them.
    await page.locator('ca-overview .head').evaluate((e) => Promise.all(e.getAnimations().map((a) => a.finished)));
    const state = await box(page.locator('ca-overview .head .st'));
    for (const fig of await figs.all()) {
      const b = await box(fig);
      expect(Math.abs(b.y - state.y)).toBeLessThan(2);
      expect(b.x).toBeGreaterThan(state.x + state.width - 2);
    }
  });

  test('at the width beside a task pane, the figures in one row under the state; on a phone, two to a row', async ({ page }) => {
    const rows = async () =>
      new Set(await Promise.all((await page.locator('ca-overview .figs .fig').all()).map(async (f) => Math.round((await box(f)).y)))).size;
    await page.setViewportSize({ width: 720, height: 900 });
    await page.goto('/?run=docs');
    await expect(page.locator('ca-overview .figs .fig').first()).toBeVisible();
    expect(await rows()).toBe(1);
    expect((await box(page.locator('ca-overview .figs'))).y).toBeGreaterThan((await box(page.locator('ca-overview .head .st'))).y + 10);
    await page.setViewportSize({ width: 390, height: 844 });
    await expect.poll(rows).toBe(2);
  });

  test('the switch beside the time axis draws the pipeline graph in its place, kept in the URL, and back', async ({ page }) => {
    await page.goto('/?run=docs');
    const sw = page.locator('ca-overview cae-segmented');
    await sw.getByRole('radio', { name: 'Graph' }).click();
    await expect(graph(page).locator('.dag').first()).toBeVisible();
    await expect(waterfall(page)).toHaveCount(0);
    expect(params(page).chart).toBe('graph');
    await page.reload();
    await expect(graph(page).locator('.dag').first()).toBeVisible();
    await page.locator('ca-overview cae-segmented').getByRole('radio', { name: 'Timeline' }).click();
    await expect(waterfall(page)).toBeVisible();
    expect(params(page).chart).toBeUndefined();
  });

  test('the breakdowns are closed under one heading; a breakdown alone on its row takes the whole row', async ({ page }) => {
    await page.setViewportSize({ width: 1440, height: 900 });
    await page.goto('/?run=docs');
    const parts = page.locator('ca-overview .band.parts > section');
    await expect(parts.first()).toBeHidden();
    await page.locator('ca-overview details.parts-d > summary').click();
    await expect(parts.first()).toBeVisible();
    const n = await parts.count();
    const band = (await page.locator('ca-overview .band.parts').boundingBox())!;
    const last = (await parts.nth(n - 1).boundingBox())!;
    // The band runs from the overview's one edge to the other, no line at its sides: a part alone on its row is as wide as the band.
    if (n % 2 === 1) expect(Math.round(last.width)).toBe(Math.round(band.width));
    else expect(last.width).toBeLessThan(band.width / 2 + 1);
  });
});
