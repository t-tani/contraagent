// The demo pipeline's runs (demo agent, no pauses): failover, resends, refused
// inputs, transcripts and contracts for the monitor to show; a run whose task
// emits rows and is sent notices (survey.py); and a run whose reviews ask the flow
// code questions (asks.py).
import { execFileSync } from 'node:child_process';
import { mkdirSync, rmSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

export default function globalSetup(): void {
  const where = fileURLToPath(new URL('./.runs/', import.meta.url));
  // Made anew every time: runs left from older code would test what that code wrote.
  rmSync(where, { recursive: true, force: true });
  mkdirSync(where, { recursive: true });
  const project = fileURLToPath(new URL('../..', import.meta.url));
  // An earlier run of the nested flow over one more bundle: the forecast of the demo's `analyse` run.
  execFileSync('uv', ['run', '--project', project, 'python', fileURLToPath(new URL('./earlier.py', import.meta.url))], {
    cwd: where,
    stdio: 'inherit',
  });
  // A run whose survey emits rows and is sent notices, before the demo's: it is not the latest run.
  execFileSync('uv', ['run', '--project', project, 'python', fileURLToPath(new URL('./survey.py', import.meta.url))], {
    cwd: where,
    stdio: 'inherit',
  });
  // A run whose reviews ask questions, one answered by the flow code and one by the run with no value; not the latest run either.
  execFileSync('uv', ['run', '--project', project, 'python', fileURLToPath(new URL('./asks.py', import.meta.url))], {
    cwd: where,
    stdio: 'inherit',
  });
  execFileSync('uv', ['run', '--project', project, 'python', '-m', 'contraagent.docs.examples.demo.run', '--no-serve', '--fast'], {
    cwd: where,
    stdio: 'inherit',
  });
}
