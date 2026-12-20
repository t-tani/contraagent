// @vitest-environment happy-dom
import { afterEach, describe, expect, it, vi } from 'vitest';
import { defineElement } from '../core/define.js';
import { CaeTranscript } from './transcript.js';
import type { ToolCard, TranscriptMemory, TranscriptSection } from './types.js';

defineElement('cae-transcript', CaeTranscript);

// A test may put its own clipboard on navigator; the next one sees the page's again.
const clipboard = Object.getOwnPropertyDescriptor(navigator, 'clipboard');
afterEach(() => {
  if (clipboard) Object.defineProperty(navigator, 'clipboard', clipboard);
  else delete (navigator as { clipboard?: unknown }).clipboard;
});

const section = (id: string, items: TranscriptSection['items'] = [], more: Partial<TranscriptSection> = {}): TranscriptSection => ({
  id,
  title: `Session ${id}`,
  items,
  ...more,
});

const call = (id: string, icon: string, more: Partial<ToolCard> = {}): ToolCard => ({
  type: 'tool',
  id,
  name: icon,
  icon,
  summary: `${id}.txt`,
  output: 'ok',
  status: 'ok',
  ...more,
});

/** Lets the element update, run what it scheduled after the update, and update again. */
const settle = async (el: CaeTranscript) => {
  await el.updateComplete;
  await frame();
  await el.updateComplete;
};

const frame = () => new Promise((done) => requestAnimationFrame(() => done(null)));

async function mount(props: Partial<CaeTranscript>) {
  const el = document.createElement('cae-transcript');
  Object.assign(el, props);
  const events: string[] = [];
  for (const name of ['cae-section-change', 'cae-section-shown', 'cae-load-earlier'] as const)
    el.addEventListener(name, (e) => events.push(`${name} ${JSON.stringify(e.detail)}`));
  document.body.append(el);
  await el.updateComplete;
  await frame();
  const root = el.shadowRoot!;
  return { el, root, events };
}

/** Puts the scroller of `el` at `top`, with a fixed height: happy-dom lays nothing out. */
function scrollTo(root: ShadowRoot, top: number, height = 1000) {
  const sc = root.querySelector<HTMLElement>('.scroller')!;
  Object.defineProperty(sc, 'scrollHeight', { configurable: true, value: height });
  Object.defineProperty(sc, 'clientHeight', { configurable: true, value: 200 });
  sc.scrollTop = top;
  sc.dispatchEvent(new Event('scroll'));
}

const text = (n: Element | null | undefined) => n?.textContent?.replace(/\s+/g, ' ').trim();

/** A memory over plain sets, as a host keeps one. */
function memoryOver(open: Set<string>): TranscriptMemory {
  return {
    isOpen: (id) => open.has(id),
    setOpen: (id, on) => void (on ? open.add(id) : open.delete(id)),
    scroll: () => undefined,
    setScroll: () => undefined,
  };
}

describe('cae-transcript', () => {
  it('shows the latest section on one line of time, and a picker above two sections', async () => {
    const { el, root, events } = await mount({
      sections: [
        section('a', [{ type: 'message', id: 'm1', text: 'first' }], { verdict: { tone: 'failed', text: 'failed', tip: 'it broke' } }),
        section(
          'b',
          [
            { type: 'prompt', id: 'p', text: 'do it' },
            { type: 'message', id: 'm2', text: 'second' },
            { type: 'line', id: 'n', text: 'log line' },
            { type: 'tool', id: 't', name: 'Bash', icon: 'bash', summary: 'ls', output: 'a b', status: 'ok' },
          ],
          { facts: ['model-x'], footer: { tone: 'attention', title: 'Checks failed', list: ['x: wrong'] } },
        ),
      ],
    });
    const tabs = [...root.querySelectorAll<HTMLButtonElement>('.stab')];
    expect(tabs.map((t) => text(t))).toEqual(['✕failedSession a', 'Session b model-x']);
    expect(tabs[1]?.getAttribute('aria-pressed')).toBe('true');
    expect(tabs[0]?.title).toBe('it broke');
    // each row: its mark on the line, then what it shows; the agent's own words carry no head
    expect([...root.querySelectorAll('.spine > .row')].map((n) => n.className.split(' ').slice(1, 3).join(' '))).toEqual([
      'msg prompt',
      'msg say',
      'sysline',
      'toolcard ok',
      'verdict',
    ]);
    expect(root.querySelector('.say .mk')?.getAttribute('aria-label')).toBe('Assistant');
    expect(root.querySelector('.say .hd')).toBeNull();
    expect(root.querySelector('.verdict li')?.textContent).toBe('x: wrong');
    // how the section ended: its tone on the row, a cross drawn on the line (no glyph of a font)
    expect(root.querySelector<HTMLElement>('.verdict')?.dataset['tone']).toBe('attention');
    expect(root.querySelector('.verdict .mk svg path')?.getAttribute('d')).toBe('M2.2 2.2l5.6 5.6M7.8 2.2l-5.6 5.6');
    expect(root.querySelector('.verdict .mk')?.textContent?.trim()).toBe('');
    expect(events).toContain('cae-section-shown {"index":1}');

    tabs[0]!.click();
    expect(events).toContain('cae-section-change {"index":0}');
    el.shown = 0;
    await el.updateComplete;
    expect(root.querySelector('.say .tx')?.textContent).toBe('first');
    tabs[1]!.click();
    expect(events).toContain('cae-section-change {"index":null}');
    el.remove();
  });

  it('shows who ran a session as facts on one line, and opens its folded texts under it with a copy button', async () => {
    let copied = '';
    Object.defineProperty(navigator, 'clipboard', {
      value: { writeText: (t: string) => Promise.resolve(void (copied = t)) },
      configurable: true,
    });
    const { el, root } = await mount({
      sections: [
        section('a', [], {
          tags: [
            { label: 'model', value: 'small-2', bare: true },
            { label: 'role', value: 'writer', look: 'quiet' },
          ],
          details: [
            { id: 'cmd', summary: 'Command line', text: 'agent -p', code: true },
            { id: 'prompt', summary: 'Prompt (6 characters)', text: 'do it.', copy: 'Copy prompt' },
          ],
        }),
      ],
    });
    expect([...root.querySelectorAll('.head .fact')].map((f) => text(f))).toEqual(['model small-2', 'role writer']);
    expect(root.querySelector('.head .fact .sr')?.textContent).toBe('model'); // the value says what it is: its label is for screen readers
    const [cmd, prompt] = root.querySelectorAll<HTMLButtonElement>('.dtog');
    expect(cmd!.getAttribute('aria-expanded')).toBe('false');
    expect(cmd!.hasAttribute('aria-controls')).toBe(false); // nothing to point at while closed
    cmd!.click();
    prompt!.click();
    await el.updateComplete;
    expect(cmd!.getAttribute('aria-expanded')).toBe('true');
    expect(root.getElementById(cmd!.getAttribute('aria-controls')!)?.textContent?.trim()).toBe('agent -p');
    // the command line names no copy button; the prompt does
    const copies = [...root.querySelectorAll<HTMLButtonElement>('.dbox .cp')];
    expect(copies.map((b) => b.getAttribute('aria-label'))).toEqual(['Copy prompt']);
    copies[0]!.click();
    await vi.waitFor(() => expect(copied).toBe('do it.'));
    await vi.waitFor(() => expect(copies[0]!.textContent?.trim()).toBe('Copied'));
    expect(copies[0]!.hasAttribute('aria-label')).toBe(false); // its name is what it says now
    expect(root.querySelector('[role=status]')?.textContent).toBe('Copied');
    el.remove();
  });

  it('opens a tool card from its header, copies its command and output, and a web search lists its pages', async () => {
    let copied = '';
    Object.defineProperty(navigator, 'clipboard', {
      value: { writeText: (t: string) => Promise.resolve(void (copied = t)) },
      configurable: true,
    });
    const { el, root } = await mount({
      sections: [
        section('a', [
          call('b', 'bash', { body: 'ls -l', output: 'a\nb' }),
          {
            type: 'tool',
            id: 'w',
            name: 'web_search',
            icon: 'search',
            summary: 'lit',
            query: 'lit elements',
            output: 'raw',
            status: 'ok',
            links: [{ title: 'Lit', url: 'https://lit.dev/' }],
          },
        ]),
      ],
    });
    const [bash, web] = root.querySelectorAll<HTMLElement>('.toolcard');
    bash!.querySelector<HTMLElement>('.th')!.click();
    await el.updateComplete;
    const copies = [...bash!.querySelectorAll<HTMLButtonElement>('.tb .cp')];
    expect(copies.map((b) => b.getAttribute('aria-label'))).toEqual(['Copy command', 'Copy output']);
    copies[1]!.click();
    await vi.waitFor(() => expect(copied).toBe('a\nb'));

    expect(web!.dataset['tool']).toBe('web-search');
    // the tool's icon before its name, hidden from screen readers: the name is the card's words
    expect(bash!.querySelector('.tn > svg.tic')?.getAttribute('aria-hidden')).toBe('true');
    expect(bash!.querySelector('.tn')?.textContent).toBe('bash');
    expect(web!.querySelector('.tic circle')).not.toBeNull();
    expect(web!.querySelector('.ti')?.textContent).toBe('1 result');
    const head = web!.querySelector<HTMLElement>('.th')!;
    expect(head.getAttribute('aria-expanded')).toBe('false');
    head.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
    await el.updateComplete;
    expect(head.getAttribute('aria-expanded')).toBe('true');
    expect(web!.querySelector('.wq b')?.textContent).toBe('lit elements');
    expect(web!.querySelector<HTMLAnchorElement>('.links a')?.href).toBe('https://lit.dev/');
    expect(web!.querySelector('.host')?.textContent).toBe('lit.dev');
    el.remove();
  });

  it('folds three or more reads and searches in a row into one line, which opens; one switch opens them all and is kept', async () => {
    const open = new Set<string>();
    const items = [
      call('r1', 'read'),
      call('r2', 'read'),
      call('g1', 'grep'),
      { type: 'message' as const, id: 'm', text: 'next' },
      call('r3', 'read'),
      call('r4', 'read', { status: 'error' }), // a failed read stays on its own, and ends the run
      call('r5', 'read'),
    ];
    const { el, root } = await mount({ sections: [section('a', items)], memory: memoryOver(open) });
    const group = root.querySelector<HTMLButtonElement>('.gh')!;
    expect(root.querySelectorAll('.gh')).toHaveLength(1);
    expect([...group.querySelectorAll('.f')].map((f) => f.textContent)).toEqual(['2 reads', '1 search']);
    expect(group.title).toBe('read r1.txt\nread r2.txt\ngrep g1.txt');
    expect([...root.querySelectorAll('.toolcard')].map((c) => (c as HTMLElement).dataset['card'])).toEqual(['r3', 'r4', 'r5']);

    expect(group.getAttribute('aria-expanded')).toBe('false');
    group.click();
    await el.updateComplete;
    expect(group.getAttribute('aria-expanded')).toBe('true');
    expect(open.has('group:r1')).toBe(true);
    expect(root.querySelectorAll('.toolcard')).toHaveLength(6);
    group.click();
    await el.updateComplete;

    // the switch above the content: every group open, without its line
    const all = root.querySelector<HTMLButtonElement>('.tbtn.all')!;
    expect(text(all)).toBe('Expand reads and searches');
    all.click();
    await el.updateComplete;
    expect(text(all)).toBe('Collapse reads and searches');
    expect(all.getAttribute('aria-expanded')).toBe('true');
    expect(root.querySelector('.gh')).toBeNull();
    expect(root.querySelectorAll('.toolcard')).toHaveLength(6);
    expect(open.has('groups')).toBe(true);
    el.remove();
  });

  it('counts the failed tool calls of the section shown and moves to the next of them', async () => {
    const { el, root } = await mount({
      sections: [section('a', [call('x', 'bash', { status: 'error' }), call('y', 'read'), call('z', 'edit', { status: 'error' })])],
    });
    const fails = () => text(root.querySelector('.fails'));
    expect(fails()).toBe('✕2 failed tool calls');
    const next = [...root.querySelectorAll<HTMLButtonElement>('.tbtn')].find((b) => b.textContent?.trim() === 'Show next')!;
    expect(next.getAttribute('aria-describedby')).toBe('fails');
    next.click();
    await el.updateComplete;
    expect(fails()).toBe('✕1 of 2 failed tool calls');
    expect(root.activeElement).toBe(root.querySelector('[data-card=x] .th'));
    next.click();
    await el.updateComplete;
    expect(fails()).toBe('✕2 of 2 failed tool calls');
    expect(root.activeElement).toBe(root.querySelector('[data-card=z] .th'));
    el.remove();
  });

  it('ends a live section with what runs now: a running last call is that end, one above later items is named, else the wait for the model', async () => {
    const running = call('b', 'bash', { summary: 'make check', output: null, status: 'running' });
    const { el, root } = await mount({ sections: [section('a', [running])], live: true });
    expect(root.querySelector('.live')).toBeNull(); // the running call is the live end
    // there from the start: when it started is not known
    expect(root.querySelector('[data-card=b] cae-elapsed')).toBeNull();

    el.sections = [section('a', [running, { type: 'message', id: 'm', text: 'meanwhile' }])];
    await settle(el);
    expect(text(root.querySelector('.live'))).toBe('running bash make check');
    expect(root.querySelector('.live .sr')?.textContent).toBe('running');

    const later = call('c', 'read', { output: null, status: 'running' });
    el.sections = [section('a', [{ ...running, output: 'done', status: 'ok' }, { type: 'message', id: 'm', text: 'meanwhile' }, later])];
    await settle(el);
    // arrived while the reader watched: its time shows
    const since = root.querySelector<HTMLElement & { since: number }>('[data-card=c] cae-elapsed')!;
    expect(Date.now() - since.since).toBeLessThan(1000);
    expect(root.querySelector('[data-card=c]')!.classList.contains('fresh')).toBe(true);

    el.sections = [
      section('a', [
        { ...running, output: 'done', status: 'ok' },
        { type: 'message', id: 'm', text: 'meanwhile' },
        { ...later, output: 'x', status: 'ok' },
      ]),
    ];
    await settle(el);
    expect(text(root.querySelector('.live'))).toBe('Waiting for the model');
    el.live = false;
    await el.updateComplete;
    expect(root.querySelector('.live')).toBeNull();
    el.remove();
  });

  it('counts what arrives below while the reader is scrolled up, keeps the section being read, and goes back on End', async () => {
    const one = section('a', [{ type: 'message', id: 'm1', text: 'x' }]);
    const { el, root, events } = await mount({ sections: [one], count: 1 });
    scrollTo(root, 0); // scrolled up: no longer following
    el.sections = [one];
    el.count = 4;
    await settle(el);
    expect(root.querySelector('.newer')?.textContent?.trim()).toBe('Show 3 new events');

    el.sections = [one, section('b', [], { title: 'Correction round 1' })];
    el.count = 5;
    await settle(el);
    expect(el.shownIndex).toBe(0); // pinned to the one being read
    expect(root.querySelector('.newer')?.textContent?.trim()).toBe('Show Correction round 1');
    root
      .querySelector<HTMLElement>('.th, .say')
      ?.dispatchEvent(new KeyboardEvent('keydown', { key: 'End', bubbles: true, composed: true }));
    await el.updateComplete;
    expect(el.shownIndex).toBe(1);
    expect(root.querySelector('.newer')).toBeNull();
    expect(events.filter((e) => e.startsWith('cae-section-shown'))).toEqual([
      'cae-section-shown {"index":0}',
      'cae-section-shown {"index":1}',
    ]);
    el.remove();
  });

  it('asks for earlier content, and keeps the line the reader looked at where it was once it arrives', async () => {
    const { el, root, events } = await mount({ sections: [section('a', [{ type: 'message', id: 'm2', text: 'later' }])], earlier: 3 });
    await settle(el);
    const sc = root.querySelector<HTMLElement>('.scroller')!;
    let height = 1000;
    Object.defineProperty(sc, 'scrollHeight', { configurable: true, get: () => height });
    Object.defineProperty(sc, 'clientHeight', { configurable: true, value: 200 });
    sc.scrollTop = 40;
    const back = root.querySelector<HTMLButtonElement>('.back')!;
    expect(back.textContent?.trim()).toBe('Show 3 earlier lines');
    back.click();
    back.click(); // once on its way, asked for once
    expect(events.filter((e) => e.startsWith('cae-load-earlier'))).toEqual(['cae-load-earlier {}']);
    // a live page arrives while they are on their way: the button stays, and nothing above the reader moves
    el.sections = [
      section('a', [
        { type: 'message', id: 'm2', text: 'later' },
        { type: 'message', id: 'm3', text: 'live' },
      ]),
    ];
    await el.updateComplete;
    expect(root.querySelector('.back')?.getAttribute('aria-disabled')).toBe('true');
    expect(sc.scrollTop).toBe(40);
    // the content again, from further back, with the lines before it: 600 px more of it above
    height = 1600;
    el.sections = [
      section('a', [
        { type: 'message', id: 'm1', text: 'earlier' },
        { type: 'message', id: 'm2', text: 'later' },
        { type: 'message', id: 'm3', text: 'live' },
      ]),
    ];
    el.earlier = 0;
    await el.updateComplete;
    expect(sc.scrollTop).toBe(640);
    expect(root.querySelector('.back')).toBeNull();
    el.remove();
  });

  it('restores the position from its memory once the content arrives, and keeps open cards there', async () => {
    const open = new Set(['t']);
    const saved: unknown[] = [];
    const memory = { ...memoryOver(open), scroll: () => ({ stick: false, top: 0 }), setScroll: (at: unknown) => void saved.push(at) };
    const card = call('t', 'read', { name: 'Read', summary: 'a.txt', output: null, status: 'running' });
    const { el, root } = await mount({ sections: [section('a', [card])], loading: true, memory, live: true });
    expect(root.querySelector('.tb')).not.toBeNull(); // open from memory
    expect(root.querySelector('.st-run')).not.toBeNull();
    el.loading = false;
    await el.updateComplete;
    await new Promise((done) => setTimeout(done, 0));
    scrollTo(root, 10);
    expect(saved).toEqual([{ stick: false, top: 10 }]);
    root.querySelector<HTMLElement>('.th')!.click();
    expect(open.has('t')).toBe(false);
    el.live = false;
    await el.updateComplete;
    expect(root.querySelector('.st-int')?.textContent?.trim()).toBe('◌ interrupted');
    el.remove();
  });
});
