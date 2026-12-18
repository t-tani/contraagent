# Scheduling benchmark: main

contraagent 0.14.0 (commit b7b9991) on Python 3.12.9, 20 seeds, one minute of agent work run in 0.2 s. Written by `benchmarks/schedule.py`, whose docstring says what each figure means. Minutes of agent work, the median over the seeds; `worst` is the largest makespan.

| scenario | run | makespan | worst | idle slot time | deferred | done by deadline | cost after deadline (USD) | would fit |
|---|---|---|---|---|---|---|---|---|
| demo | first | 35.22 | 49.93 | 10.83 | 0.0 | - | - | - |
| demo | second | 38.67 | 54.55 | 18.79 | 0.0 | - | - | - |
| demo-one-review | first | 35.34 | 50.89 | 8.52 | 0.0 | - | - | - |
| demo-one-review | second | 35.24 | 49.39 | 13.5 | 0.0 | - | - | - |
| demo-loop | first | 42.41 | 59.39 | 16.03 | 0.0 | - | - | - |
| demo-loop | second | 43.88 | 56.13 | 17.36 | 0.0 | - | - | - |
| demo-deadline | first | 22.2 | 33.98 | 14.16 | 5.0 | 35.84 | 0.7 | 2.0 |
| demo-deadline | second | 21.53 | 33.35 | 12.41 | 5.0 | 37.66 | 0.8 | 5.0 |
| demo-one-review-deadline | first | 21.5 | 35.25 | 12.95 | 5.0 | 36.46 | 0.85 | 2.0 |
| demo-one-review-deadline | second | 29.69 | 44.34 | 13.67 | 7.0 | 37.25 | 1.77 | 1.5 |
| analysis | first | 40.25 | 76.94 | 41.5 | 0.0 | - | - | - |
| analysis | second | 42.2 | 80.26 | 46.02 | 0.0 | - | - | - |
| chains | first | 60.16 | 70.91 | 3.42 | 0.0 | - | - | - |
| chains | second | 60.72 | 70.44 | 2.8 | 0.0 | - | - | - |
| fan-in | first | 43.48 | 49.36 | 10.1 | 0.0 | - | - | - |
| fan-in | second | 42.16 | 49.17 | 4.27 | 0.0 | - | - | - |
| claims | first | 45.02 | 62.78 | 27.45 | 0.0 | - | - | - |
| claims | second | 43.14 | 65.08 | 18.36 | 0.0 | - | - | - |
| competing | first | 42.8 | 61.51 | 14.8 | 0.0 | - | - | - |
| competing | second | 40.7 | 62.97 | 10.46 | 0.0 | - | - | - |
| time-box | first | 34.17 | 60.72 | 7.73 | 4.5 | 62.72 | 1.58 | 0.0 |
| time-box | second | 36.59 | 60.87 | 11.98 | 5.0 | 60.75 | 1.92 | 0.0 |

## Scenarios

- `demo`: `docs`: async, a review loop per unit, every review approving; 8 units, 3 slots.
- `demo-one-review`: `docs_one_review`: the same tasks as `demo`, one review per unit (up to 0.6.2 created without waiting); the note does not wait for the review.
- `demo-loop`: `demo` with reviews that send the summary back (35% of first reviews, 20% of later ones).
- `demo-deadline`: `demo` under a run deadline of 15 minutes (60% of its median work over the slots), `write_note` and `report` in shield boxes.
- `demo-one-review-deadline`: `demo-one-review` under the same deadline.
- `analysis`: the analysis example: nested flows, the parsers claim `heavy` (one at a time); 5 bundles, 3 slots.
- `chains`: chains of 1, 3 and 7 tasks, the long ones queued last; 3 of each, 2 slots.
- `fan-in`: 3 fan-outs of 4 then a join, 3 of 2 then a join and 4 checks; 3 slots.
- `claims`: 6 units through a `db` claim (capacity 1) beside 6 free ones; 3 slots.
- `competing`: chains, fan-in and claims as three pipelines in one run; 3 slots.
- `time-box`: 8 topics (2 drafts, or 4 deep tasks, then `finish`) in a time box of 27 minutes (60% of the median work over the slots), each `finish` in a shield box; 3 slots.
