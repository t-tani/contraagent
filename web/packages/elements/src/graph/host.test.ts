import { describe, expect, it } from 'vitest';
import { markStep, type Slot } from './host.js';

const slot = (id: string): Slot => ({ m: { id, state: 'done', label: id }, series: id });

describe('markStep', () => {
  // Two rows of three: a . b / . c .
  const slots = [slot('a'), null, slot('b'), null, slot('c'), null];

  it('moves by one or by a row, then on past the empty slots', () => {
    expect(markStep(slots, 0, 'ArrowRight', 3)).toBe(2);
    expect(markStep(slots, 2, 'ArrowLeft', 3)).toBe(0);
    expect(markStep(slots, 0, 'ArrowDown', 3)).toBe(4);
    expect(markStep(slots, 4, 'ArrowUp', 3)).toBe(0);
    expect(markStep(slots, 2, 'ArrowDown', 3)).toBeNull();
    expect(markStep(slots, 0, 'ArrowLeft', 3)).toBeNull();
  });

  it('goes to the first and the last mark, and does not move on another key', () => {
    expect(markStep(slots, 4, 'Home', 3)).toBe(0);
    expect(markStep(slots, 0, 'End', 3)).toBe(4);
    expect(markStep(slots, 0, 'Enter', 3)).toBeNull();
  });
});
