import { describe, expect, it } from 'vitest';
import { anyWorker, workerLabel } from './worker.js';

describe('worker', () => {
  it('names the worker, and none for the run host', () => {
    expect([workerLabel('gpu'), workerLabel(''), workerLabel(null)]).toEqual(['gpu', 'none', 'none']);
  });
  it('is shown only when an attempt or a hop ran on one', () => {
    expect(anyWorker([{ worker: '' }, { worker: '', hops: [{ worker: '' }] }])).toBe(false);
    expect(anyWorker([{ worker: '', hops: [{ worker: 'gpu' }] }])).toBe(true);
    expect(anyWorker([{ worker: 'gpu' }])).toBe(true);
  });
});
