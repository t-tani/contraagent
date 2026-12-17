import { describe, expect, it } from 'vitest';
import { axisTicks } from './axis.js';

describe('axisTicks', () => {
  it('takes the shortest round step that puts at most the marks asked in the range', () => {
    const { step, ticks } = axisTicks({ start: 0, end: 17_000 }, 10);
    expect(step).toBe(2000);
    expect(ticks.map((t) => t.t)).toEqual([2000, 4000, 6000, 8000, 10000, 12000, 14000, 16000]);
    expect(ticks[0]!.at).toBeCloseTo(2 / 17);
  });

  it('marks whole multiples of the step, none at the start itself', () => {
    const { ticks } = axisTicks({ start: 1500, end: 6200 }, 5);
    expect(ticks.map((t) => t.t)).toEqual([2000, 3000, 4000, 5000, 6000]);
  });

  it('steps in minutes and hours for a long range', () => {
    expect(axisTicks({ start: 0, end: 50 * 60e3 }, 6).step).toBe(10 * 60e3);
    expect(axisTicks({ start: 0, end: 9 * 3600e3 }, 6).step).toBe(2 * 3600e3);
  });
});
