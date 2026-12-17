// @vitest-environment happy-dom
// The overview's layout: the run's strip heads it, then its problems and its outputs on one
// panel, the figures in lines of text, and the pipeline with the timeline under it; an empty
// state is one line; the running tasks show while the run is live.
import { emptyRunState, type Info, type JournalRow, type Procs, type RunState } from '@contraagent/api';
import { afterEach, describe, expect, it } from 'vitest';
import './ca-overview.js';

const INFO = { title: 'contraagent', panels: [], api_version: '0' } as unknown as Info;

const row = (key: string, ok: boolean): JournalRow => ({
  ts: '2026-10-14T00:00:05+00:00',
  key,
  kind: 'k',
  unit: key,
  stop: ok ? 'completed' : 'error',
  ok,
  reason: ok ? '' : 'boom',
});

function procs(running: number, maxWorkers: number | null = 4): Procs {
  return {
    run: 'r',
    alive: true,
    pid: 1,
    argv: [],
    started_at: '2026-10-14T00:00:00+00:00',
    max_workers: maxWorkers,
    run_group: 'r',
    tree: [],
    python_tasks: [],
    launches: Array.from({ length: running }, (_, i) => ({
      key: `k-${i}`,
      kind: 'k',
      unit: `u${i}`,
      pid: 10 + i,
      age_s: 3,
      plugin: '',
      model: 'm',
      role: '',
      cmd: '',
    })),
  } as unknown as Procs;
}

async function overview(state: Partial<RunState>, info: Info = INFO): Promise<ShadowRoot> {
  const el = document.createElement('ca-overview');
  Object.assign(el, { state: { ...emptyRunState(), ...state }, info, run: 'r' });
  document.body.append(el);
  await el.updateComplete;
  return el.shadowRoot!;
}

/** A card's name: its heading's own text (or the link it is), without the facts on its right. */
const name = (h: Element): string =>
  [...h.childNodes]
    .filter((n) => n.nodeType === Node.TEXT_NODE || (n instanceof Element && n.matches('a.hl')))
    .map((n) => n.textContent)
    .join('')
    .trim();
const headings = (root: ShadowRoot): string[] => [...root.querySelectorAll('section > h3')].map(name);
const statusCards = (root: ShadowRoot): string[] => [...root.querySelectorAll('.band.status section > h3')].map(name);

afterEach(() => document.body.replaceChildren());

describe('ca-overview', () => {
  it('heads the page with the run, then its problems and outputs on one panel, the figures, the pipeline and the timeline under it', async () => {
    const root = await overview({ journal: [row('a', false)] });
    expect(headings(root).slice(0, 4)).toEqual(['Run', 'Problems', 'Outputs', 'Totals']);
    expect(statusCards(root)).toEqual(['Problems', 'Outputs']);
    expect(root.querySelector('.band.status')?.classList.contains('hairline-grid')).toBe(true);
    // The figures are lines of text, no card around them; the run's state is one line too.
    expect(root.querySelector('.figures ca-kpis')?.hasAttribute('compact')).toBe(true);
    expect(root.querySelector('.figures')?.classList.contains('panel')).toBe(false);
    expect(root.querySelector('.strip ca-run-driver')?.hasAttribute('compact')).toBe(true);
    // The timeline is the part of the pipeline's panel under the graph.
    const stage = [...root.querySelectorAll('.stage > section > h3')].map(name);
    expect(stage).toEqual(['Pipeline', 'Timeline']);
    expect(headings(root).indexOf('Timeline')).toBe(headings(root).indexOf('Pipeline') + 1);
  });

  it('with nothing wrong, says so beside the run: no problems and the outputs, in a line each, and no panel of their own', async () => {
    const root = await overview({ journal: [row('a', true)] });
    expect(statusCards(root)).toEqual([]);
    expect(root.querySelector('.band.status')).toBeNull();
    const lines = root.querySelector('.strip .strip-end')!;
    expect(lines.querySelector('.blank')).toBeNull();
    const ok = lines.querySelector('.ok')!;
    expect(ok.textContent?.trim()).toBe('✓No problems'); // the mark and the word, apart by the line's gap
    expect(ok.querySelector('[aria-hidden="true"]')?.textContent).toBe('✓');
  });

  it('lists a failed task under its problems', async () => {
    const root = await overview({ journal: [row('a', false)] });
    expect(root.querySelector('.problems .ok')).toBeNull();
    expect(root.querySelector('.problems .fl-name')?.textContent).toContain('k · a');
  });

  it('shows the first problems of a run with many, and leads to the rest in the history', async () => {
    const root = await overview({ journal: Array.from({ length: 8 }, (_, i) => ({ ...row(`t${i}`, false), reason: 'x'.repeat(400) })) });
    const problems = root.querySelector('.problems')!;
    expect(problems.querySelectorAll('.fl')).toHaveLength(5);
    const more = problems.querySelector<HTMLAnchorElement>('.more a')!;
    expect(more.textContent?.trim()).toBe('3 more in history');
    const went: unknown[] = [];
    root.host.addEventListener('ca-navigate', (e) => went.push((e as CustomEvent).detail));
    more.click();
    expect(went).toEqual([{ tab: 'journal', stop: 'bad' }]);
    // A long reason is one line; its whole text is in the tooltip.
    const line = problems.querySelector<HTMLElement>('.fl > div.meta')!;
    expect(line.title).toBe('x'.repeat(400));
    expect(getComputedStyle(line).whiteSpace).toBe('nowrap');
  });

  it('lists a task done after retrying apart from the problems: no problem, then the task in a group of its own', async () => {
    const root = await overview({ journal: [row('a', false), { ...row('a', true), attempt: 1 }] });
    expect(root.querySelector('.problems .ok')?.textContent?.trim()).toBe('✓No problems');
    // No heading repeats the rows' status: the group is named for screen readers, set apart by a rule.
    expect(root.querySelector('.problems h4')).toBeNull();
    const group = root.querySelector('.problems .recovered[role="group"]')!;
    expect(group.getAttribute('aria-label')).toBe('Done after retrying');
    expect(group.querySelector('.fl-name')?.textContent).toContain('k · a');
    expect(group.querySelector('.fl')?.textContent).toContain('done after retrying');
  });

  it('makes the Outputs and Process tree headings the links to their tabs', async () => {
    const root = await overview({ journal: [row('a', true)] });
    const went: unknown[] = [];
    root.host.addEventListener('ca-navigate', (e) => went.push((e as CustomEvent).detail));
    root.querySelector<HTMLAnchorElement>('.strip .clean-out a.hl')!.click();
    expect(went).toEqual([{ tab: 'outputs' }]);
    document.body.replaceChildren();
    const failed = await overview({ journal: [row('a', false)] });
    const to: unknown[] = [];
    failed.host.addEventListener('ca-navigate', (e) => to.push((e as CustomEvent).detail));
    failed.querySelector<HTMLAnchorElement>('.outputs h3 a.hl')!.click();
    expect(to).toEqual([{ tab: 'outputs' }]);
    expect(failed.querySelector('.outputs h3 .r')).toBeNull();
  });

  it('shows no running tasks for a run that is over: its state says so', async () => {
    const root = await overview({ journal: [row('a', true)] });
    expect(headings(root)).not.toContain('Running tasks');
  });

  it('while live: one line beside the run when none runs, a panel of their own when some do', async () => {
    const idle = await overview({ procs: procs(0) });
    expect(idle.querySelector('.strip')?.textContent).toContain('No tasks running');
    expect(idle.querySelector('.running')).toBeNull();
    document.body.replaceChildren();
    const busy = await overview({ procs: procs(2) });
    expect(busy.querySelector('.strip')?.textContent).not.toContain('No tasks running');
    expect(busy.querySelector('.running h3')?.textContent).toContain('Running tasks');
    expect(busy.querySelector('.running ca-workers')).not.toBeNull();
  });

  it('states the limit of tasks running at once only when the run recorded one', async () => {
    const known = await overview({ procs: procs(2) });
    expect(known.querySelector('.running h3 .r')?.textContent?.trim()).toBe('2 of 4 running at once');
    document.body.replaceChildren();
    const unknown = await overview({ procs: procs(2, null) });
    expect(unknown.querySelector('.running h3 .r')?.textContent?.trim()).toBe('2 running at once');
  });

  const panel = (name: string, scope?: 'run' | 'trends') => ({ name, title: name, description: '', icon: '', ...(scope ? { scope } : {}) });

  it('lists the run panels as custom views, never a trends panel, and none at all without a run panel', async () => {
    const both = await overview(
      { journal: [row('a', true)] },
      { ...INFO, panels: [panel('cycle'), panel('quality', 'trends'), panel('cost', 'trends')] },
    );
    expect([...both.querySelectorAll('.views .pcard b')].map((b) => b.textContent)).toEqual(['cycle']);
    document.body.replaceChildren();
    const trendsOnly = await overview({ journal: [row('a', true)] }, { ...INFO, panels: [panel('quality', 'trends')] });
    expect(headings(trendsOnly)).not.toContain('Custom views');
  });

  it('sums up a typed body by its title or first tile, an untyped one by its keys', async () => {
    const info = { ...INFO, panels: [panel('a'), panel('b'), panel('c'), panel('d')] };
    const root = await overview(
      {
        journal: [row('a', true)],
        panels: {
          a: { type: 'blocks', blocks: [{ type: 'tiles', tiles: [{ id: 'n', label: 'Topics', value: 12 }] }] },
          b: { type: 'table', title: 'Sources', columns: [], rows: [] },
          c: { type: 'columns', x: [], series: [] },
          d: { open: 1, closed: 2 },
        },
      },
      info,
    );
    const peeks = [...root.querySelectorAll('.views .pcard')].map((c) => c.querySelector('.pc-peek')?.textContent ?? null);
    expect(peeks).toEqual(['Topics: 12', 'Sources', null, '2 keys: open, closed']);
  });
});
