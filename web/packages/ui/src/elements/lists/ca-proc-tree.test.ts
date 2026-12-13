// @vitest-environment happy-dom
import type { Procs } from '@contraagent/api';
import { describe, expect, it } from 'vitest';
import './ca-proc-tree.js';
import type { CaProcTree } from './ca-proc-tree.js';

const procs = (extra: Partial<Procs>): Procs => ({
  run: 'r',
  alive: true,
  pid: 1,
  argv: [],
  started_at: '',
  max_workers: 4,
  run_group: '',
  launches: [],
  tree: [],
  python_tasks: [],
  ...extra,
});

describe('ca-proc-tree', () => {
  it("draws a launch on a worker under the worker's name, with the processes it reported", async () => {
    const el: CaProcTree = document.createElement('ca-proc-tree');
    el.procs = procs({
      launches: [
        {
          key: 'summarize-a',
          kind: 'summarize',
          unit: 'a',
          role: '',
          model: '',
          plugin: '',
          worker: 'gpu',
          pid: 70,
          age_s: 9,
          cmd: 'claude -p',
          full_cmd: 'claude -p --model m',
          children: [{ pid: 71, age_s: 2, cmd: 'bash -c', full_cmd: 'bash -c make test', children: [] }],
        },
      ],
    });
    document.body.append(el);
    await el.updateComplete;
    const text = el.shadowRoot?.textContent ?? '';
    expect(text).toContain('Worker gpu');
    expect(text).toContain('70');
    expect(text).toContain('71');
    expect(text).not.toContain('No running processes');
    el.remove();
  });
});
