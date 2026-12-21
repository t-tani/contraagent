// "Load earlier": the lines before the first one held come page by page, from the
// first line when fewer than 3000 are left, and the transcript is folded again with
// them before what it holds, the live pages that arrived meanwhile included.
import type { MonitorClient, StreamPage, TranscriptEvent } from '@contraagent/api';
import { describe, expect, it } from 'vitest';
import { applyEvents, emptyTranscript } from '../adapters/transcript/model.js';
import { StreamController } from './stream.js';

const line = (i: number) => ({ type: 'message_update', delta: `line ${i}\n` }) as unknown as TranscriptEvent;
const lines = (from: number, to: number) => Array.from({ length: to - from }, (_, i) => line(from + i));

/** A client over a transcript of `total` lines, one event each, whose pages hold at most `most` events. */
function clientOver(total: number, most: number) {
  const asked: [number, number | undefined][] = [];
  const client = {
    stream: (_run: string, _key: string, since = 0, until?: number): Promise<StreamPage> => {
      asked.push([since, until]);
      const end = Math.min(until ?? total, since + most);
      const page: StreamPage = { events: lines(since, end), total, behind: 0, end };
      return Promise.resolve(page);
    },
  } as unknown as MonitorClient;
  return { client, asked };
}

const host = () => ({
  addController: () => {},
  removeController: () => {},
  requestUpdate: () => {},
  updateComplete: Promise.resolve(true),
});

describe('StreamController.loadEarlier', () => {
  it('loads the lines before the first one held, page by page, and folds them before it', async () => {
    const c = new StreamController(host());
    const held = lines(3500, 3600);
    c.load('k', { events: held });
    c.behind = 3500;
    const { client, asked } = clientOver(3600, 1500);
    const loading = c.loadEarlier(client, 'r', 'k');
    // until the lines are in, nothing moves: the lines before stay as they were
    expect(c.behind).toBe(3500);
    // a live page arrives meanwhile
    c.append([line(3600)]);
    await loading;
    expect(asked).toEqual([
      [500, 3500],
      [2000, 3500],
    ]);
    expect(c.behind).toBe(500);
    const all = emptyTranscript();
    const shown = applyEvents(all, [...lines(500, 3500), ...held, line(3600)]);
    expect(c.model).toEqual(all);
    expect(c.count).toBe(shown);
  });

  it('reads from the first line when fewer than 3000 are before, and leaves nothing before', async () => {
    const c = new StreamController(host());
    c.load('k', { events: lines(1200, 1300) });
    c.behind = 1200;
    const { client, asked } = clientOver(1300, 1500);
    await c.loadEarlier(client, 'r', 'k');
    expect(asked).toEqual([[0, 1200]]);
    expect(c.behind).toBe(0);
  });

  it('keeps what it holds, and the lines before it, when a request fails', async () => {
    const c = new StreamController(host());
    c.load('k', { events: lines(10, 20) });
    c.behind = 10;
    const before = c.model;
    const client = { stream: () => Promise.reject(new Error('offline')) } as unknown as MonitorClient;
    await c.loadEarlier(client, 'r', 'k');
    expect(c.behind).toBe(10);
    expect(c.model).toBe(before);
  });
});
