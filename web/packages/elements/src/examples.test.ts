// @vitest-environment happy-dom
// docs/examples is documentation: the elements it uses exist, each example
// mounts, the theme sets only properties the elements read, and the page reads
// only properties a theme sets.
import { readFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { describe, expect, it } from 'vitest';
import './define/all.js';
import { tokenStyles } from './styles/index.js';
import { themeRules } from './themes/data.js';

// Vitest runs from web/ (under happy-dom, import.meta.url is not a file URL).
const DIR = join(process.cwd(), 'packages', 'elements', 'docs', 'examples');
const read = (f: string) => readFileSync(join(DIR, f), 'utf8');
const files = readdirSync(DIR);
const modules = files.filter((f) => f.endsWith('.ts'));
// Imported as the file loads, so that a test's time limit is for its checks alone.
const examples = await Promise.all(
  modules.map((f) => import(`../docs/examples/${f.slice(0, -3)}.ts`) as Promise<{ mount: (host: HTMLElement) => void }>),
);
/** The `cae-*` event names (CaeEventMap): an example names them as it listens. */
const EVENTS = new Set(
  [...readFileSync(join(process.cwd(), 'packages', 'elements', 'src', 'core', 'events.ts'), 'utf8').matchAll(/'(cae-[a-z-]+)':/g)].map(
    (m) => m[1],
  ),
);

describe('docs/examples', () => {
  it('uses only elements this package defines', () => {
    const tags = new Set(modules.flatMap((f) => [...read(f).matchAll(/['<](cae-[a-z-]+)/g)].map((m) => m[1]!)));
    const known = [...tags].filter((t) => !EVENTS.has(t));
    expect(known.length).toBeGreaterThan(0);
    for (const t of known) expect(customElements.get(t), t).toBeDefined();
  });

  it.each(modules.map((f, i) => [f, examples[i]!] as const))('%s mounts into a host', (_f, mod) => {
    const host = document.createElement('div');
    document.body.append(host);
    mod.mount(host);
    expect(host.children.length).toBeGreaterThan(0);
    host.remove();
  });

  it('themes only with --ca-* properties the elements read', () => {
    const read_ = new Set([...tokenStyles.cssText.matchAll(/var\((--ca-[a-z0-9-]+)/g)].map((m) => m[1]));
    const set = [...read('theme.css').matchAll(/(--ca-[a-z0-9-]+)\s*:/g)].map((m) => m[1]);
    expect(set.length).toBeGreaterThan(0);
    for (const p of set) expect(read_.has(p), p).toBe(true);
  });

  it('styles the page only with --ca-* properties a theme sets', () => {
    const rules = themeRules();
    const used = [...read('page.css').matchAll(/var\((--ca-[a-z0-9-]+)/g)].map((m) => m[1]!);
    expect(used.length).toBeGreaterThan(0);
    for (const p of used) expect(rules, p).toContain(`${p}:`);
  });
});
