# contraagent web

The monitor's web UI and the documentation site, a pnpm workspace:
`packages/api` (types, client, feeds, store), `packages/elements` (generic
elements), `packages/ui` (the contraagent elements), `apps/monitor` (the page)
and `apps/docs` (the site). The root `AGENTS.md` applies here too.

## Commands

Node 22, pnpm through `corepack enable`; pnpm installs only versions published at
least 14 days ago. Run these in `web/`:

```
pnpm install
pnpm check         # generated types current, translations complete, tsc, pnpm lint, vitest
pnpm lint          # oxlint (.oxlintrc.json), oxfmt --check (.oxfmtrc.json), dependency-cruiser (.dependency-cruiser.mjs)
pnpm format        # oxfmt: formats the code in place
pnpm sonar         # eslint-plugin-sonarjs's recommended rules, as hints for a review, not failures (.oxlintrc.sonar.json)
pnpm build         # rebuilds src/contraagent/_internal/monitor/static (committed; CI fails if stale) and the site
pnpm check:dist    # the packages as an npm consumer sees them, the gzip budgets (size-budgets.json), the registry tarballs (no image, no file: or workspace: dependency)
pnpm gen           # the TypeScript types from the monitor's openapi.json
pnpm i18n          # extract msg() strings to packages/ui/xliff, rebuild src/locales
pnpm e2e           # build, then Playwright against the real monitor over the demo runs (playwright.config.ts)
pnpm e2e:site      # build, then Playwright against the documentation site as built (playwright.site.config.ts, e2e/site/)
pnpm dev           # live-reload UI against a monitor on :8787
pnpm run docs      # the documentation site, live reload (`pnpm docs` is pnpm's own command)
pnpm screenshots   # the READMEs' and docs' screenshots; --only readme,ui,elements
pnpm tarballs      # the three packages as tarballs/*.tgz to install from this checkout
pnpm tarballs:registry  # the same tarballs as the release publishes them to npm
```

Chromium stops every request in progress when a network interface of the host is added
or removed, as when a container starts or stops, even a request to 127.0.0.1
(`net::ERR_NETWORK_CHANGED`). A page whose module does not load draws no live element,
and its end-to-end test fails with the requests that failed. On a host that runs
containers beside the tests, run them in a network namespace of their own, which has
only the loopback interface:

```
unshare -rn sh -c 'ip link set lo up && pnpm e2e'
```

The two suites gate different things. `pnpm e2e` covers the monitor and what ships in
the Python package and the npm packages; it is a required check of every pull request
and of a release (`.github/workflows/ci.yml`). `pnpm e2e:site` covers the
documentation site; it runs on a pull request that changes the site's inputs
(`.github/workflows/site.yml`) and before each deploy of the site
(`.github/workflows/pages.yml`), and it gates neither a merge nor a release.

## Layers

`api` and `elements` come first and never import each other; `ui` imports both;
`apps/*` import the packages only through the subpaths in their `exports`. Within
`elements` and `ui` the folders are ranked (`ui`: `core/`, `words/` and `lib/`,
`adapters/`, `controllers/`, `elements/<folder>/`, `define/`), and a folder imports
only earlier ranks. The full table is `.dependency-cruiser.mjs`, which `pnpm lint`
checks over every import; `packages/ui/src/layers.test.ts` checks what dependency-cruiser
cannot see: an element module of another folder is imported bare (it registers a tag),
and an `.astro` file imports a package through its `exports`.

Beyond the imports:

- An element renders what its properties give it and sends events: `ca-*` from `ui`
  (`core/events.ts`), `cae-*` from `elements` (its own `core/events.ts`). Only
  `ca-monitor` holds the store and the view router. Describe the events with `@fires`
  (`packages/ui/src/fires.test.ts` checks them against what the element sends).
- A `cae-*` element takes plain data and its words (`strings`); `elements` holds no
  contraagent data, no `msg()` and no glossary word in a public name (the layers
  test checks the names).
- No module changes the page at import: the page or `ca-monitor` sets up the
  languages (`configureLocales()`) and the themes (`adoptThemes()`).

## Browsers

The monitor and the elements are written for the browsers of now: Chrome, Edge,
Firefox and Safari in their current versions.

- A feature that is Baseline Widely available is used as it is.
- A feature that is Baseline Newly available is used when the page still reads and
  works without it: behind `@supports` or a test of the property, with the plain
  form as the other branch (a tab's line is its border, and slides only where
  anchor positioning exists).
- A feature of limited availability only adds to what already works (a text scale
  from the operating system, a finer line break in Japanese).
- No polyfill is loaded. A fallback is a few lines of the page's own.

`unit` tests run in happy-dom, which has no popover, no anchor positioning and no
container queries: what depends on them is tested in `e2e/`.

## Form

A screen gives its room to what the reader came for, and its layout says what a
value is. A label, a heading or a chip's prefix that repeats what the place or the
value already says is not shown; it stays for a screen reader (`.sr`). A state with
nothing to report takes a line, not a card.

- Sizes come from the scale (`--font-size-xs` to `--font-size-2xl`, in rem;
  `--radius-sm`, `--radius-md`, `--radius-lg`). A glyph drawn in a box of a fixed
  size is the only text sized in px.
- A shape has one role. A status, a count and a value are tags
  (`--radius-sm`): a status is tinted and marked, a value is not. A button, a
  field and a row have `--radius-md`. What opens over the page has
  `--radius-lg`. A switch is a quiet trough of options, its chosen option on the
  panel's surface with a line round it.
- Room and surfaces part things before lines do. A line parts the parts of a view
  (`--line`); a faint line parts the rows of a table or a timeline
  (`--line-faint`).
- The overview, the tasks and the history are ledgers: their strips run from
  edge to edge of the view, a line between each two, with no outer corners. A
  panel elsewhere is one flat surface with a line around it: no gradient, no
  shadow, no box inside it but a discrete thing (a graph's node). Only what opens
  over the page has a shadow. A canvas that pans and zooms (the pipeline graph)
  carries a faint grid of crosses, its only pattern.
- A colour is a status, the accent or an identity. The accent is a pointer: the
  focus, the chosen tab's line, a selection's edge. A state's words are in the
  text's colour and its mark carries the status.
- Text is IBM Plex Sans; figures (counts, times, costs, an axis), the labels over
  them, a table's column headings, identifiers and code are IBM Plex Mono, with
  digits of one width. The monitor's page brings both faces (`apps/monitor/public/`,
  their license beside them).
- An icon is drawn in lines (SVG in `currentColor`), never a font glyph. The status
  marks ✓ ✕ ◌ are text, beside a word.
- What is drawn with a fill, a shadow or a gradient alone is gone in forced
  colours: a status and a selection get a line or a system colour there
  (`@media (forced-colors: active)`), and no layout uses a transparent border.
- A key handler of a text field returns while an input method composes text
  (`isComposing`, and key code 229).

## Text the UI shows

Every visible string is wrapped in `msg()` (`@lit/localize`) and every element class
is `@localized()`. Translations are in `packages/ui/xliff/<locale>.xlf`; Japanese
follows `packages/ui/xliff/GLOSSARY.md`, and `pnpm check` fails while a message has no
translation. The words for run data come from `packages/ui/src/words/`, one word per
thing, as listed in `packages/ui/WORDS.md`.

The UI states facts about the run. It never narrates what the monitor or contraagent
does, will do, or lets the reader do: no "checked once", "the agent is asked to fix
it", "you can see ... in ...", "open X to ...", "this is to prevent ...". Show a
state, a count, a cause or a value instead ("Not started: input
out/review/zeta.json is missing because review · zeta did not finish", "No
transcript", "2 corrections"). A tooltip may define a term in a short noun phrase or
add a fact about this item, never a policy. A button's name (verb and object, "Show
source") and a key hint ("↑↓ Enter Esc") name an action; they are not narration.

Many readers do not read English as a first language, and some read the monitor
through machine translation. Keep one form for each kind of text:

- Case: sentence case for tabs, headings, column names, buttons, tile labels,
  empty-state titles and tooltips ("Scheduled tasks"); values in chips and pills, and
  code, stay as they are ("done", `journal.jsonl`).
- Names and separators: a task is `kind · unit` everywhere (`kindUnit`), and `·`
  appears only there. Facts on screen stand apart by space or by their place (a
  label over its value, a column), never by a glyph: "Attempt 1  done  0.2s
  $0.061" (`factLine`, or a span each); a tooltip or a screen reader's text
  joins them as a reader reads them, with commas ("attempt 1, done, 0.2s",
  `1 回目、完了、0.2s`: `facts`). A list of names is a row of chips
  (`taskChip`) or one per line.
- Punctuation: at most one `:` in a string (a label and its value or cause); no em
  dash. `→` means "changed to" or "then" only, never a link or a button.
- Links and buttons: a link names where it goes, as a noun ("Failed attempts in
  history"); a button names its action, verb and object ("Show source"); no arrows.
- Status marks: ✓ ✕ ◌ only, always next to a word and hidden from screen readers; no
  meaning carried by a glyph or a color alone.
- Empty and unknown: an empty value is "none", an unknown number "—", an empty list
  "No <things>", with a known reason after ` | `.
- Numbers and time: the number first ("3 web searches"); "characters", not "chars";
  one duration format ("<0.1s", "4.2s", "2m 05s", "1h 02m"); dates that read the same
  in every locale; absolute times in rows and chips.
- Causes: name the cause the data has ("... failed checks"); never "X or Y" when the
  data knows which.
- Global English: common words; no idioms, phrasal verbs or slang; no abbreviations
  but API, JSON, CLI, USD and units (B, k, M). Labels may be noun phrases; a string
  that states a cause or a relation keeps its verbs and articles. Positive forms ("All
  attempts done").

## Documentation and the site

Each web package's documentation is its `README.md` (the index) and `docs/*.md`,
with examples in `docs/examples/` that compile in the tests (`docs/tsconfig.json`,
`examples.test.ts`). Elements are described in `custom-elements.json`, from JSDoc.

The site (`apps/docs`, Astro Starlight) holds only its landing page, the live
examples and the generated references; `scripts/collect.py` copies the packages'
documentation into it and fails on a quote, a link or an image that does not
resolve. The site shows elements live, never as screenshots (`LIVE` in
`collect.py`); a paragraph under `<!-- not on the site -->` is for readers of the
files only. No page runs a command when it renders: the landing page reads
`src/fixtures/landing-outputs.json` and the live examples `src/fixtures/demo-run.json`
and `public/demo/data/` (how to rewrite them: the root `AGENTS.md`).

The site is served under the base path that `apps/docs/site.ts` names
(`.github/workflows/pages.yml` deploys it from `main`). A
component or a page of `src/` writes each link and file reference as a path from the
site's root passed through `withBase()` (`src/lib/base.ts`); the collected pages link
to each other with relative URLs. The end-to-end tests serve the built site under the
base only, and `e2e/site/docs-links.spec.ts` fails on a link or a request that misses it.

Screenshots are for readers of the repository: a package's `docs/images/` stays out
of its tarball (`"!docs/images"`). The root README's screenshots in
`docs/assets/readme/` come from the showcase runs (`scripts/showcase.py`); each is one
region of a view at most 880 CSS px wide, captured at device scale 2 and never
scaled, shown as `<img ... width="<its CSS width>">`.
