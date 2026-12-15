// @vitest-environment happy-dom
// A flow call's arrival order: its items in order, each a task's chip with its emitted row or
// its result, the first item a resume chose anew, and a count past those listed.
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

describe('arrival orders', () => {
  it('lists the items in order, names the first one a resume chose anew, and counts those past twelve', () => {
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
    const lines = [...box.querySelectorAll('li')].map(text);
    expect(lines.slice(0, 3)).toEqual([
      'survey · a emitted row 1',
      'verify-a-0 result chosen anew on a resume',
      'survey · a emitted row 2',
    ]);
    expect(lines).toHaveLength(13);
    expect(lines.at(-1)).toBe('+2');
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
    const lines = [...box.querySelectorAll('li')].map(text);
    expect(lines.slice(12)).toEqual(['+3', 'survey · a emitted row 16 chosen anew on a resume', '+4']);
    expect(box.querySelectorAll('li')[13]!.getAttribute('value')).toBe('16');
  });
});
