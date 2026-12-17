# @contraagent/ui

The contraagent monitor and each of its views as web components (Lit):
`<ca-monitor>` is the whole monitor, and every view is an element of its own,
from the transcript to the timeline. An element renders the data you set on its
properties and reports what the reader asks for as an event; it never fetches
unless it is one of the few that tail a live feed. They work in any page or
framework. The data comes from [`@contraagent/api`](../api/README.md); the
generic parts they are built from (design tokens, themes, primitives, `cae-*`
elements) are [`@contraagent/elements`](../elements/README.md), a package of
its own for pages that need no contraagent data.

The words used here (run, task, attempt, round, element, view route, ...) are
contraagent's, each with one meaning: `contraagent docs concepts` in the Python
package.

## Getting it

Every monitor serves the kit as one ES module at `/app.js`: the elements
register themselves, and the client, store and helpers are its exports. Start
the monitor with `--cors-origin` naming your page's origin.

```html
<script type="module" src="http://127.0.0.1:8787/app.js"></script>
<ca-monitor base-url="http://127.0.0.1:8787" history="memory"></ca-monitor>
```

Install the package from the npm registry, which brings `@contraagent/api` and
`@contraagent/elements` with it:

```
npm install @contraagent/ui
```

A checkout of the repository packs its own version ([Use it from a
checkout](#use-it-from-a-checkout)). In a page with
a build step, import the package once: every element registers itself. Lit and
Lit Localize are peer dependencies. Importing changes nothing else in the page:
call `configureLocales()` for the languages and `adoptThemes(document)` for the
themes, or let `<ca-monitor>` call both when it connects.

```ts
import '@contraagent/ui';
import { configureLocales } from '@contraagent/ui/localize';
import { adoptThemes } from '@contraagent/elements/themes';

configureLocales();
adoptThemes(document);
```

One view alone is a subpath; it registers its `ca-*` elements and the `cae-*`
elements they render, and nothing of the other views:

```ts
import '@contraagent/ui/transcript'; // <ca-transcript>
```

The views are `monitor`, `overview`, `pipeline-graph`, `task-view`,
`transcript`, `task-table`, `journal-table`, `contracts`, `definitions`,
`kpis`, `timeline` and `procs`. `adapters`, `words`, `core` and `localize`
hold functions and register nothing. `@contraagent/ui/bundle` is one
self-contained, minified module (Lit and the translations included) for pages
without a build step.

## The views

Each view over a run of the demo pipeline, in the contraagent Light theme.

<!-- not on the site -->
On the [documentation site](https://t-tani.github.io/contraagent/node/ui/), each view is live in place of
its screenshot, fed with the same run.

`<ca-monitor>`, the whole monitor (`monitor`): the run's header, its tabs, and the overview.

![The monitor's overview of a finished run: its state, 44 of 44 tasks done, its time and cost, no problems, and every task on one time axis with the tasks running at once under them](docs/images/monitor.webp)

`<ca-pipeline-graph>` (`pipeline-graph`): the flow by function and loop, a mark per task.

![The pipeline graph of a review loop: prepare, summarize, a loop of score, review and revise, then write_note, every task done](docs/images/pipeline-graph.webp)

`<ca-task-view>` (`task-view`): one task's agent sessions, transcript, input, output and definition; the rows it emitted, the notices sent to it and the questions it asked with their answers, live from the run's store (`emitted`, `notices`, `asks`).

![The task view of write_note · alpha, done after 1 correction: the first agent session's transcript and the two checks its output failed](docs/images/task-view.webp)

`<ca-journal-table>` (`journal-table`): every attempt with its outcome, coding agent, model, tokens, cost and time.

![The history of the summarize tasks: 8 attempts, all done, one with 1 correction and one after a model switch](docs/images/journal-table.webp)

`<ca-task-table>` (`task-table`): every task with its status.

![The tasks of kind summarize: 8 tasks, all done](docs/images/task-table.webp)

`<ca-contracts>` (`contracts`): every checked file and its result.

![The outputs of a run: 44 checked files, all passed](docs/images/contracts.webp)

`<ca-definitions>` (`definitions`): each kind's interface and its plugin's files.

![The task definitions of a run: each kind with its role or Python, its tasks and attempts; for review, its plugin directory, output and role file](docs/images/definitions.webp)

`<ca-kpis>` (`kpis`): the run's totals. A tile that counts tasks or attempts is a link to them, and `no-highest-cost` leaves the kind with the highest cost out of the cost tile, for a page that shows the cost by kind beside it. `compact` sets the totals in lines of text.

![The totals of a run: tasks, attempts, cost, tokens, failed attempts, not started, agent session time, retries, corrections and model switches](docs/images/kpis.webp)

`<ca-timeline>` (`timeline`): each attempt as a bar on a time axis, a lane per kind.

![The timeline of a run: the attempts of each kind as bars over 23 seconds](docs/images/timeline.webp)

## Use it from a checkout

In the repository's `web/` (Node 22, pnpm through `corepack enable`):

```
pnpm install && pnpm tarballs
```

`pnpm tarballs` builds `@contraagent/api`, `@contraagent/elements` and
`@contraagent/ui` and writes one `.tgz` file for each to `web/tarballs/`. A
tarball names the others it depends on by their absolute path there. Then, in
your project, install the three, with npm or pnpm:

```
npm install <checkout>/web/tarballs/*.tgz
pnpm add <checkout>/web/tarballs/*.tgz
```

## Documentation

- [Embed the monitor](docs/embed.md): the whole monitor inside a page or an application of your own.
- [Live data](docs/live-data.md): elements fed by the client, the live feeds and the store.
- [Events and the view route](docs/events.md): what elements ask for, and how the monitor keeps the reader's place.
- [Theming](docs/theming.md): colours and fonts as `--ca-*` custom properties.
- [Languages](docs/languages.md): English and Japanese, and how to add a language.

Every element's properties, attributes and events are in `custom-elements.json`,
generated from the sources with the package.

A `::code` line quotes a file of the package; the [documentation site](https://t-tani.github.io/contraagent/) shows the quoted lines in place. The same declarations, with their comments, are in `dist/**/*.d.ts`.
