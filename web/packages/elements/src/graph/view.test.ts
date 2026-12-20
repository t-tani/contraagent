import { describe, expect, it } from 'vitest';
import { fitView, gridTile, zoomView } from './view.js';

describe('fitView', () => {
  it('shows a small graph at its own size, centred, in a frame as tall as the graph', () => {
    expect(fitView(600, 200, 1200, 600)).toEqual({ k: 1, x: 300, y: 0, h: 200 });
  });

  it('scales a wide graph down to the frame width', () => {
    expect(fitView(2400, 400, 1200, 600)).toEqual({ k: 0.5, x: 0, y: 0, h: 200 });
  });

  it('scales a tall graph down to the frame height, and centres it', () => {
    const v = fitView(600, 2000, 1200, 500);
    expect(v.k).toBe(0.25);
    expect(v.h).toBe(500);
    expect(v.x).toBe((1200 - 150) / 2);
  });

  it('keeps a band at the bottom clear: the frame is taller by it, and the graph is centred above it', () => {
    expect(fitView(600, 200, 1200, 600, 0, 40)).toEqual({ k: 1, x: 300, y: 0, h: 240 });
    const v = fitView(600, 2000, 1200, 540, 0, 40);
    expect(v.k).toBe(0.25);
    expect(v.h).toBe(540);
    expect(v.y).toBe(0);
    expect(fitView(600, 100, 1200, 600, 300, 40).y).toBe((300 - 40 - 100) / 2);
  });
});

describe('zoomView', () => {
  it('keeps the point under the cursor still, within the limits', () => {
    const v = zoomView({ k: 1, x: 0, y: 0 }, 2, 100, 50, 0.1, 4);
    expect(v).toEqual({ k: 2, x: -100, y: -50 });
    expect(zoomView({ k: 1, x: 0, y: 0 }, 10, 0, 0, 0.1, 4).k).toBe(4);
  });
});

describe('gridTile', () => {
  it("pans with the drawing, a tile 24 px wide at the drawing's own size", () => {
    expect(gridTile({ k: 1, x: 300, y: 50 })).toEqual({ step: 24, x: 12, y: 2 });
    expect(gridTile({ k: 1, x: -10, y: 0 })).toEqual({ step: 24, x: 14, y: 0 });
  });

  it('follows the zoom, doubled or halved to stay from 20 to under 40 px apart, in whole pixels', () => {
    expect(gridTile({ k: 0.9, x: 0, y: 0 }).step).toBe(22);
    expect(gridTile({ k: 0.8, x: 0, y: 0 }).step).toBe(38);
    expect(gridTile({ k: 0.5, x: 0, y: 0 }).step).toBe(24);
    expect(gridTile({ k: 0.1, x: 0, y: 0 }).step).toBe(38);
    expect(gridTile({ k: 2.5, x: 0, y: 0 }).step).toBe(30);
    expect(gridTile({ k: 1.5, x: 0, y: 0 }).step).toBe(36);
  });
});
