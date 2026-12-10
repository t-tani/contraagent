// The layers of the web packages (AGENTS.md, "Layers"), as dependency-cruiser checks
// them over every import of packages/*/src and apps/*/src (`pnpm lint`). What it cannot
// see, the kind of an import statement, packages/ui/src/layers.test.ts checks.
import { readdirSync, readFileSync } from 'node:fs';

const UI = 'packages/ui/src';
const ELEMENTS = 'packages/elements/src';

/** The folders of `dir`, relative to web/. */
const folders = (dir) =>
  readdirSync(new URL(`./${dir}`, import.meta.url), { withFileTypes: true })
    .filter((d) => d.isDirectory() && d.name !== 'node_modules' && d.name !== 'dist')
    .map((d) => d.name);

/** The folders of ui's elements/: each imports names only from itself and shared/. */
const UI_FOLDERS = folders(`${UI}/elements`).filter((f) => f !== 'shared');

/** The folders of @contraagent/elements in layer order: a folder imports only from itself and the ranks before it. */
const ELEMENTS_LAYERS = [
  ['core'],
  ['themes'],
  ['styles'],
  ['primitives'],
  ['code'],
  ['table', 'matrix', 'transcript', 'tiles', 'lanes', 'checks', 'json', 'markdown', 'count', 'charts', 'tree'],
  ['graph'],
  ['define'],
];
const unranked = folders(ELEMENTS).filter((f) => !ELEMENTS_LAYERS.flat().includes(f));
if (unranked.length) throw new Error(`.dependency-cruiser.mjs: give ${unranked.join(', ')} a rank in ELEMENTS_LAYERS`);

/** The workspace packages, by folder, with the workspace packages each depends on. */
const PACKAGES = folders('packages').map((dir) => {
  const m = JSON.parse(readFileSync(new URL(`./packages/${dir}/package.json`, import.meta.url), 'utf8'));
  const deps = Object.keys({ ...m.dependencies, ...m.peerDependencies, ...m.devDependencies });
  return { dir, uses: deps.filter((d) => d.startsWith('@contraagent/')).map((d) => d.slice('@contraagent/'.length)) };
});

/** An npm package, by its name: pnpm's store keeps it under `node_modules/<name>/` too. */
const npm = (names) => `node_modules/(${names.join('|')})/`;

/** @type {import('dependency-cruiser').IForbiddenRuleType[]} */
const LAYERS = [
  ...PACKAGES.flatMap(({ dir, uses }) => {
    const others = PACKAGES.map((p) => p.dir).filter((d) => d !== dir);
    const undeclared = others.filter((d) => !uses.includes(d));
    return [
      {
        name: `${dir}-imports-packages-by-name`,
        comment: `packages/${dir} imports another package by its name, not by a relative path.`,
        from: { path: `^packages/${dir}/` },
        to: { path: `^packages/(${others.join('|')})/`, dependencyTypes: ['local'] },
      },
      ...(undeclared.length
        ? [
            {
              name: `${dir}-imports-its-dependencies`,
              comment: `packages/${dir} imports another workspace package only when its package.json depends on it.`,
              from: { path: `^packages/${dir}/` },
              to: { path: `^packages/(${undeclared.join('|')})/` },
            },
          ]
        : []),
    ];
  }),
  {
    name: 'api-has-no-ui',
    comment: '@contraagent/api has no UI: not lit, @lit/*, @contraagent/ui or @contraagent/elements.',
    from: { path: '^packages/api/src/' },
    to: { path: [npm(['lit', '@lit/[^/]+']), '^packages/(ui|elements)/'] },
  },
  {
    name: 'elements-is-generic',
    comment: '@contraagent/elements is generic: no other @contraagent package, no @lit/localize.',
    from: { path: `^${ELEMENTS}/` },
    to: { path: [npm(['@lit/localize']), '^packages/(?!elements/)'] },
  },
  {
    name: 'apps-import-packages-by-name',
    comment: 'A page imports a package by its name, through its exports (an import outside them does not resolve).',
    from: { path: '^apps/[^/]+/src/' },
    to: { path: '^packages/', dependencyTypes: ['local'] },
  },
  {
    name: 'ui-core-is-lowest',
    comment: 'core/ is the lowest layer of ui: it imports neither words/, lib/, adapters/, controllers/ nor elements/.',
    from: { path: `^${UI}/core/` },
    to: { path: `^${UI}/(words|lib|adapters|controllers|elements)/` },
  },
  {
    name: 'ui-words-and-lib-before-adapters',
    comment: 'words/ and lib/ come before adapters/, controllers/ and elements/.',
    from: { path: `^${UI}/(words|lib)/` },
    to: { path: `^${UI}/(adapters|controllers|elements)/` },
  },
  {
    name: 'ui-adapters-before-controllers',
    comment: 'adapters/ comes before controllers/ and elements/.',
    from: { path: `^${UI}/adapters/` },
    to: { path: `^${UI}/(controllers|elements)/` },
  },
  {
    name: 'ui-controllers-before-elements',
    comment: 'controllers/ comes before elements/.',
    from: { path: `^${UI}/controllers/` },
    to: { path: `^${UI}/elements/` },
  },
  {
    name: 'ui-define-is-last',
    comment: 'define/ is the last layer of ui: the subpaths entries, imported only by index.ts.',
    from: { path: `^${UI}/`, pathNot: `^${UI}/(index\\.ts|define/)` },
    to: { path: `^${UI}/define/` },
  },
  ...UI_FOLDERS.map((a) => ({
    name: `ui-elements-${a}-own-folder`,
    comment: `elements/${a}/ imports only its own files and shared/; from another folder, only an element module that registers a tag it renders (a bare import, layers.test.ts).`,
    from: { path: `^${UI}/elements/${a}/` },
    to: { path: `^${UI}/elements/(?!(${a}|shared)/)`, pathNot: `^${UI}/elements/[^/]+/ca-[^/]+\\.ts$` },
  })),
  ...ELEMENTS_LAYERS.flatMap((rank, i) =>
    rank.map((a) => ({
      name: `elements-${a}-before-later-ranks`,
      comment: `${a}/ imports only from itself and the ranks before it in @contraagent/elements.`,
      from: { path: `^${ELEMENTS}/${a}/` },
      to: {
        path: `^${ELEMENTS}/(${ELEMENTS_LAYERS.slice(i)
          .flat()
          .filter((b) => b !== a)
          .join('|')})/`,
      },
    })),
  ),
].map((rule) => ({ severity: 'error', ...rule }));

/** @type {import('dependency-cruiser').IConfiguration} */
export default {
  extends: 'dependency-cruiser/configs/recommended-strict',
  forbidden: [
    ...LAYERS,
    {
      name: 'no-orphans',
      comment:
        'A module nothing imports: a config file, a type declaration, or a script of a docs page, which its .astro component imports (dependency-cruiser does not read .astro).',
      severity: 'error',
      from: { orphan: true, pathNot: ['(^|/)\\.[^/]+\\.(js|cjs|mjs|ts|json)$', '\\.d\\.(c|m)?ts$', '^apps/docs/src/components/.+\\.ts$'] },
      to: {},
    },
    {
      name: 'not-to-unresolvable',
      comment: 'An import that does not resolve; astro:content and the like are modules Astro makes.',
      severity: 'error',
      from: {},
      to: { couldNotResolve: true, pathNot: '^astro:' },
    },
  ],
  options: {
    doNotFollow: { path: 'node_modules' },
    exclude: { path: ['/dist/', '/node_modules/', '/\\.astro/', '^packages/ui/src/locales/'] },
    tsPreCompilationDeps: true,
    tsConfig: { fileName: 'tsconfig.base.json' },
    enhancedResolveOptions: {
      // In the workspace an import of @contraagent/* reads src/ (tsconfig.base.json's `source`).
      conditionNames: ['source', 'import', 'types', 'default'],
      exportsFields: ['exports'],
      mainFields: ['module', 'main', 'types'],
      extensions: ['.ts', '.js', '.mjs', '.d.ts'],
    },
  },
};
