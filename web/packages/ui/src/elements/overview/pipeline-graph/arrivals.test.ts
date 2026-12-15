// @vitest-environment happy-dom
// A flow call's arrival order: its items in order, a line each (its place, its task, its emitted
// row or its result), a divider before the first item a resume chose anew, and the count of the
// items past those listed, which opens them.
import type { Plan } from '@contraagent/api';
import { render } from 'lit';
import { describe, expect, it } from 'vitest';
import { arrivedList, ordersOf } from './arrivals.js';
import type { PipelineHost } from './host.js';

const host = (plan: Plan): PipelineHost =>
  ({
    plan,
    el: document.createElement('div'),
    links: { byKey: new Map([['survey-a', { key: 'survey-a', kind: 'survey', unit: 'a' }]]) },
  }) as unknown as PipelineHost;

const text = (el: Element) => el.textContent?.replace(/\s+/g, ' ').trim();
/** A line of the list: an item's parts, a space between two; a divider's words; a count's. */
const line = (li: Element) =>
  li.matches('.more')
    ? text(li.querySelector('summary')!)
    : [...li.children]
        .map((c) => text(c))
        .filter(Boolean)
        .join(' ');
/** The lines of the list as it is first drawn, and the lines each count opens. */
const lines = (box: Element) => [...box.querySelectorAll('ol.arrived > li')].map(line);
const opened = (box: Element) => [...box.querySelectorAll('.more')].map((m) => [...m.querySelectorAll('li')].map(line));

describe('arrival orders', () => {
  it('lists the items in order, puts a divider before the first one a resume chose anew, and folds those past twelve into their count', () => {
    const items = [
      { key: 'survey-a', row: 0 },
      { key: 'verify-a-0', row: null },
      ...Array.from({ length: 12 }, (_, i) => ({ key: 'survey-a', row: i + 1 })),
    ];
    const plan = {
      nodes: [],
      groups: [],
      flow_calls: [
        { id: '0', parent: null, function: 'flows.f', flow: [], state: 'returned', arrivals: [{ number: 0, items, chosen_anew: 1 }] },
      ],
    } as unknown as Plan;
    const h = host(plan);
    const [order] = ordersOf(h, '0');
    const box = document.createElement('div');
    render(arrivedList(h, order!), box);
    // A line an item: its place, its task, its emitted row or its result.
    expect(lines(box).slice(0, 4)).toEqual([
      '1 survey · a emitted row 1',
      'Resumed run',
      '2 verify-a-0 result',
      '3 survey · a emitted row 2',
    ]);
    expect(box.querySelector('li.anew')?.getAttribute('title')).toBe('chosen_anew');
    expect(lines(box)).toHaveLength(14);
    expect(lines(box).at(-1)).toBe('+2');
    expect(opened(box)).toEqual([['13 survey · a emitted row 12', '14 survey · a emitted row 13']]);
    expect(ordersOf(h, '0.1')).toEqual([]);
  });

  it('lists the item a resume chose anew from past the first twelve, in its place', () => {
    const items = Array.from({ length: 20 }, (_, i) => ({ key: 'survey-a', row: i }));
    const plan = {
      nodes: [],
      groups: [],
      flow_calls: [
        { id: '0', parent: null, function: 'flows.f', flow: [], state: 'returned', arrivals: [{ number: 0, items, chosen_anew: 15 }] },
      ],
    } as unknown as Plan;
    const h = host(plan);
    const box = document.createElement('div');
    render(arrivedList(h, ordersOf(h, '0')[0]!), box);
    expect(lines(box).slice(12)).toEqual(['+3', 'Resumed run', '16 survey · a emitted row 16', '+4']);
    expect(opened(box).map((o) => o.length)).toEqual([3, 4]);
  });
});
