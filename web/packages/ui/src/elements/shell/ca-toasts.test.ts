// The toasts: for a reader away from the overview, a failed attempt and the end of the run only,
// in the words the timeline and the overview's state use.
import type { JournalRow, Plan } from '@contraagent/api';
import { describe, expect, it } from 'vitest';
import { endToast, rowToast } from './ca-toasts.js';

const row = (extra: Partial<JournalRow>): JournalRow => ({
  ts: '2026-10-14T00:00:01.000+00:00',
  key: 'review-a',
  kind: 'review',
  unit: 'a',
  stop: 'completed',
  ok: true,
  reason: '',
  wall_s: 1,
  hops: [],
  ...extra,
});

describe('toasts', () => {
  it('says a failed attempt by its name, the word the timeline gives it and its reason; no other row', () => {
    expect(rowToast(row({ ok: false, stop: 'error', reason: 'tool crashed' }), 'r')).toEqual([
      'failed',
      'review · a: failed',
      'tool crashed',
      { key: 'review-a' },
    ]);
    expect(rowToast(row({}), 'r')).toBeNull();
    expect(rowToast(row({ stop: 'partial', reason: 'half' }), 'r')).toBeNull();
    expect(rowToast(row({ ok: false, stop: 'invalid_input', reason: 'input missing' }), 'r')).toBeNull();
  });

  it('says the end of the run as the overview says its state', () => {
    const plan = (state: string) => ({ nodes: [{ key: 'a', kind: 'k', unit: 'a', state, after: [] }], groups: [] }) as unknown as Plan;
    expect(endToast('docs', plan('failed'))).toEqual(['failed', 'docs: Tasks failed', '']);
    expect(endToast('docs', plan('done'))).toEqual(['done', 'docs: All tasks done', '']);
  });
});
