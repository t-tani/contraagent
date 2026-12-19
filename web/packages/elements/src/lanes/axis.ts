// The times an axis of bars marks: round steps (1s, 2s, 5s ... 1h, 2h ...) so
// that about as many marks as asked fall in the range. Pure.
import type { TimeRange } from './types.js';

const SECOND = 1e3;
const MINUTE = 60e3;
const HOUR = 3600e3;
/** The steps an axis may take, shortest first. */
const STEPS = [
  SECOND,
  2 * SECOND,
  5 * SECOND,
  10 * SECOND,
  15 * SECOND,
  30 * SECOND,
  MINUTE,
  2 * MINUTE,
  5 * MINUTE,
  10 * MINUTE,
  15 * MINUTE,
  30 * MINUTE,
  HOUR,
  2 * HOUR,
  3 * HOUR,
  6 * HOUR,
  12 * HOUR,
  24 * HOUR,
];

/** A mark of the axis: its time (epoch ms) and where it falls, 0 to 1 of the range. */
export interface AxisTick {
  t: number;
  at: number;
}

/**
 * The marks of an axis over `range`: the shortest round step that puts at most
 * `most` marks in it, each mark at a whole multiple of the step (in the local
 * time of day for steps of a minute and more), and that step in ms. No mark
 * at the range's start itself.
 */
export function axisTicks(range: TimeRange, most: number): { step: number; ticks: AxisTick[] } {
  const span = Math.max(1, range.end - range.start);
  const step = STEPS.find((s) => span / s <= Math.max(1, most)) ?? Math.ceil(span / Math.max(1, most) / HOUR) * HOUR;
  // A step of a minute or more falls on the local clock's minutes: the zone's offset from UTC is in whole minutes.
  const offset = step >= MINUTE ? new Date(range.start).getTimezoneOffset() * MINUTE : 0;
  const ticks: AxisTick[] = [];
  for (let t = Math.ceil((range.start - offset) / step) * step + offset; t <= range.end; t += step) {
    if (t > range.start) ticks.push({ t, at: (t - range.start) / span });
  }
  return { step, ticks };
}
