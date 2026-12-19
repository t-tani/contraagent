// A time box of flow code, in words.
import { describe, expect, it } from 'vitest';
import { localTime } from './format.js';
import { deadlineAtText, timeBoxFacts, timeBoxLabel, timeBoxLine } from './time-box.js';

const box = {
  number: 0,
  deadline: '2026-10-14T01:45:00.000000+00:00',
  deadline_s: 2700,
  shield: false,
  expired: false,
};

describe('timeBoxFacts', () => {
  it('says the length', () => {
    expect(timeBoxFacts(box)).toBe('45m 00s');
  });
  it('says clean-up for a shield box', () => {
    expect(timeBoxFacts({ ...box, shield: true })).toBe('45m 00s, clean-up');
  });
  it("says when a box's deadline falls, as an absolute time", () => {
    expect(deadlineAtText('2026-10-14T01:45:00.000Z')).toBe(localTime('2026-10-14T01:45:00.000Z', true));
  });
});

describe('timeBoxLine', () => {
  it('says the deadline, then the length', () => {
    expect(timeBoxLine(box)).toEqual([localTime(box.deadline, true), '45m 00s']);
  });
  it('says clean-up for a shield box, and when the deadline stopped the block', () => {
    expect(timeBoxLine({ ...box, shield: true, expired: true })).toEqual([
      localTime(box.deadline, true),
      '45m 00s',
      'clean-up',
      'Stopped at the deadline',
    ]);
  });
});

describe('timeBoxLabel', () => {
  it('numbers the box from 1 only when the flow call entered more than one', () => {
    expect(timeBoxLabel(box, 1)).toBe('Deadline');
    expect(timeBoxLabel({ ...box, number: 1 }, 2)).toBe('Deadline 2');
  });
});
