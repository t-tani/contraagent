// Runs of calls that only read fold from three on; anything else ends a run.
import { describe, expect, it } from 'vitest';
import { groupCalls } from './groups.js';
import type { ToolCard, TranscriptItem } from './types.js';

const call = (id: string, icon: string, more: Partial<ToolCard> = {}): ToolCard => ({
  type: 'tool',
  id,
  name: icon,
  icon,
  summary: id,
  output: '',
  status: 'ok',
  ...more,
});

const shape = (items: TranscriptItem[]) =>
  groupCalls(items).map((e) => (e.type === 'group' ? `[${e.cards.map((c) => c.id).join(' ')}]` : e.id));

describe('groupCalls', () => {
  it('folds three or more reads and searches in a row that returned', () => {
    expect(shape([call('a', 'read'), call('b', 'glob'), call('c', 'grep'), call('d', 'read'), call('e', 'bash')])).toEqual([
      '[a b c d]',
      'e',
    ]);
    expect(groupCalls([call('a', 'read'), call('b', 'grep'), call('c', 'read')])[0]).toMatchObject({
      id: 'group:a',
      reads: 2,
      searches: 1,
    });
  });

  it('leaves two alone, and ends a run at a call that runs, failed, edits or reads the web', () => {
    expect(shape([call('a', 'read'), call('b', 'read'), { type: 'line', id: 'n', text: '' }, call('c', 'read')])).toEqual([
      'a',
      'b',
      'n',
      'c',
    ]);
    expect(
      shape([call('a', 'read'), call('b', 'read'), call('c', 'read', { status: 'running', output: null }), call('d', 'read')]),
    ).toEqual(['a', 'b', 'c', 'd']);
    expect(shape([call('a', 'read'), call('b', 'read', { status: 'error' }), call('c', 'read')])).toEqual(['a', 'b', 'c']);
    expect(shape([call('a', 'read'), call('b', 'read', { page: 'https://x.test/' }), call('c', 'read')])).toEqual(['a', 'b', 'c']);
    expect(shape([call('a', 'read'), call('b', 'edit'), call('c', 'read')])).toEqual(['a', 'b', 'c']);
  });
});
