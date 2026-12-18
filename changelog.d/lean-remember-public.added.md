The Lean package's public list names the promise of `contraagent.remember`
(`Remembered.remember_returns_remembered`): after a call returned a value, every later call of the
task with the same name and fingerprint returns that value unchanged. `import Contraagent` brings it.
`contraagent.remember` makes no run step, so the promise speaks of the task's remembered values log.
