// @vitest-environment happy-dom
// The run picker's options: a stub run carries its mark beside its name.
import type { RunSummary } from '@contraagent/api';
import { describe, expect, it } from 'vitest';
import './ca-run-picker.js';
import type { CaRunPicker } from './ca-run-picker.js';

const run = (name: string, extra: Partial<RunSummary> = {}): RunSummary =>
  ({
    run: name,
    started_at: '2026-10-11T00:00:00Z',
    last_ts: '2026-10-11T00:01:05Z',
    running: false,
    quota: [],
    tasks: { total: 1, done: 1, failed: 0, not_started: 0, skipped: 0, running: 0, waiting: 0 },
    ...extra,
  }) as unknown as RunSummary;

describe('ca-run-picker', () => {
  it('marks a stub run beside its name, with a tooltip, and no other run', async () => {
    const el: CaRunPicker = document.createElement('ca-run-picker');
    Object.assign(el, { runs: [run('docs-stub', { stub: true }), run('docs')], current: 'docs' });
    document.body.append(el);
    await el.updateComplete;
    const items = [...el.shadowRoot!.querySelectorAll('.item')];
    expect(items[0]!.textContent).toContain('Trends'); // the pages of no run come first
    const names = items.slice(1).map((i) => i.querySelector('.nm')!);
    expect(names.map((n) => n.querySelector('.pill')?.textContent ?? '')).toEqual(['stub agent', '']);
    expect(names[0]!.querySelector('.pill')!.getAttribute('title')).toBe('Tasks played by the stub agent with scripted replies (stub)');
    el.remove();
  });

  it("writes a run's list-price estimate after its cost, with what it means in the tooltip", async () => {
    const el: CaRunPicker = document.createElement('ca-run-picker');
    Object.assign(el, { runs: [run('docs', { cost_usd: 0, list_price_usd: 0.42 }), run('analyse', { cost_usd: 1.2 })], current: 'docs' });
    document.body.append(el);
    await el.updateComplete;
    const counts = [...el.shadowRoot!.querySelectorAll('.item .sub > span:last-child')];
    expect(counts.map((c) => c.textContent)).toEqual([
      '1 of 1 tasks done | took 1m 05s | $0 | $0.420 at list price',
      '1 of 1 tasks done | took 1m 05s | $1.20',
    ]);
    expect(counts[0]!.getAttribute('title')).toBe(
      "At list price: what the agent sessions on a subscription would cost at the coding agents' list prices, not part of the cost",
    );
    expect(counts[1]!.getAttribute('title')).toBe('');
    el.remove();
  });

  it('leaves Enter, Escape and the arrow keys to an input method while it composes text', async () => {
    const el: CaRunPicker = document.createElement('ca-run-picker');
    Object.assign(el, { runs: [run('docs'), run('analyse')], current: 'docs', open: true });
    const sent: string[] = [];
    for (const name of ['ca-select-run', 'ca-navigate', 'ca-close']) el.addEventListener(name, () => sent.push(name));
    document.body.append(el);
    await el.updateComplete;
    const input = el.shadowRoot!.querySelector('input')!;
    const key = (k: string, init: KeyboardEventInit = {}) =>
      input.dispatchEvent(new KeyboardEvent('keydown', { key: k, bubbles: true, composed: true, cancelable: true, ...init }));
    // Confirming a conversion, cancelling it and choosing a candidate: none of them is the picker's.
    for (const k of ['Enter', 'Escape', 'ArrowDown']) key(k, { isComposing: true });
    // Safari sends the confirming Enter after the composition ended, with the key code 229.
    key('Enter', { keyCode: 229 });
    await el.updateComplete;
    expect(sent).toEqual([]);
    expect(el.shadowRoot!.querySelector('.item.kb')).toBeNull();
    key('Enter');
    expect(sent).toEqual(['ca-close', 'ca-navigate']); // the first option: the trends
    el.remove();
  });
});
