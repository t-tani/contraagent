// @vitest-environment happy-dom
// The tasks running at once under the timeline: a lane for the run and one for each kind
// with a limit of its own, their peaks against the limits, and a moment's numbers read
// with the keys, the tasks not run at that moment among them; the moment goes to the
// timeline, which draws its line and its time.
import { afterEach, describe, expect, it } from 'vitest';
import type { Load } from '../../adapters/concurrency.js';
import './ca-concurrency.js';
import type { CaConcurrency } from './ca-concurrency.js';

const T0 = Date.parse('2026-10-14T00:00:00Z');
const s = (x: number) => T0 + x * 1000;
const none = { slots: 0, kind: 0 };

const load: Load = {
  lanes: [
    {
      kind: null,
      limit: 2,
      steps: [
        { start: s(0), end: s(4), running: 2, waiting: { slots: 1, kind: 0 } },
        { start: s(4), end: s(10), running: 1, waiting: none },
      ],
      peak: 2,
      peakDemand: 3,
    },
    { kind: 'review', limit: 1, steps: [{ start: s(0), end: s(10), running: 1, waiting: { slots: 0, kind: 1 } }], peak: 1, peakDemand: 2 },
    { kind: 'write', limit: 3, steps: [{ start: s(0), end: s(10), running: 1, waiting: none }], peak: 1, peakDemand: 1 },
  ],
  deferrals: [{ at: s(4), key: 'b', cause: { cause: 'run_spend' }, reason: '' }],
};

async function strip(): Promise<CaConcurrency> {
  const el = document.createElement('ca-concurrency');
  Object.assign(el, { load, start: s(0), end: s(10) });
  document.body.append(el);
  await el.updateComplete;
  return el;
}

const text = (e: Element | null | undefined): string => (e?.textContent ?? '').replace(/\s+/g, ' ').trim();

afterEach(() => document.body.replaceChildren());

describe('ca-concurrency', () => {
  it('draws a lane for the run and one for a kind whose limit held tasks back, each named with its peak against its limit', async () => {
    const el = await strip();
    const lanes = [...el.shadowRoot!.querySelectorAll('.lane')];
    expect(lanes.map((l) => text(l.querySelector('.nm')))).toEqual(['Running at once Peak 2 of 2', 'review Peak 1 of 1']);
    // The limit's line, and the deferral's mark on the run's lane only.
    expect(lanes.map((l) => l.querySelectorAll('.cap').length)).toEqual([1, 1]);
    expect(lanes.map((l) => l.querySelectorAll('.dm').length)).toEqual([1, 0]);
  });

  it('reads a moment with the keys: the busiest first, then the step after; and the tasks not run at that moment', async () => {
    const el = await strip();
    const track = el.shadowRoot!.querySelector<HTMLElement>('.lane .tr')!;
    expect(track.getAttribute('role')).toBe('slider');
    track.dispatchEvent(new FocusEvent('focus'));
    await el.updateComplete;
    expect(track.getAttribute('aria-valuetext')).toMatch(/2 of 2 running, 1 waiting at the run's limit$/);
    track.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight' }));
    await el.updateComplete;
    expect(track.getAttribute('aria-valuetext')).toMatch(/1 of 2 running$/);
    track.dispatchEvent(new KeyboardEvent('keydown', { key: 'Home' }));
    await el.updateComplete;
    expect(track.getAttribute('aria-valuenow')).toBe(String(s(2)));
    // Its numbers beside the line; its time is the timeline's, at the line's top.
    expect([...el.shadowRoot!.querySelectorAll('.tip > div')].map(text)).toEqual(['2 of 2 running', "1 waiting at the run's limit"]);
    track.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }));
    await el.updateComplete;
    expect(el.shadowRoot!.querySelector('.tip')).toBeNull();
  });

  it('sends the moment read to the timeline, and null once none is', async () => {
    const el = await strip();
    const moments: (number | null)[] = [];
    el.addEventListener('ca-moment', (e) => moments.push(e.detail.at));
    const track = el.shadowRoot!.querySelector<HTMLElement>('.lane .tr')!;
    track.dispatchEvent(new FocusEvent('focus'));
    await el.updateComplete;
    track.dispatchEvent(new KeyboardEvent('keydown', { key: 'End' }));
    await el.updateComplete;
    track.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }));
    await el.updateComplete;
    expect(moments).toEqual([s(2), s(7), null]);
  });

  it('draws the tasks that ran as an area under a line, the tasks held back as a band with a dashed top, and no hatching', async () => {
    const el = await strip();
    const lane = el.shadowRoot!.querySelector('.lane')!;
    expect(lane.querySelector('pattern')).toBeNull();
    expect(lane.querySelector('path.run')!.getAttribute('d')).not.toBe('');
    expect(lane.querySelector('path.run-top')!.getAttribute('d')).toMatch(/^M/);
    // The band's top only over the steps where a limit held tasks back: the first, of 0s to 4s.
    expect(lane.querySelector('path.held-top')!.getAttribute('d')!.match(/M/g)).toHaveLength(1);
  });

  it('says at a deferral how many tasks were not run, and why', async () => {
    const el = await strip();
    const track = el.shadowRoot!.querySelector<HTMLElement>('.lane .tr')!;
    track.dispatchEvent(new FocusEvent('focus'));
    track.dispatchEvent(new KeyboardEvent('keydown', { key: 'End' }));
    await el.updateComplete;
    // The last step is 4s to 10s: its middle is far from the deferral at 4s.
    expect(track.getAttribute('aria-valuetext')).not.toMatch(/not run/);
    (el as unknown as { at: number }).at = s(4);
    await el.updateComplete;
    expect(track.getAttribute('aria-valuetext')).toMatch(/1 not run: Run cost limit reached$/);
  });
});
