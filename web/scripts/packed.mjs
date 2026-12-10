// What each package's registry tarball holds (run by `pnpm check:dist`, after
// `pnpm build`): the tarballs that `pnpm tarballs:registry` writes and the
// release workflow publishes. With tarball paths as arguments it checks those;
// with none, it packs them into a temporary directory first. Each one:
//   - holds no image: the screenshots in a package's docs/images/ are for
//     readers of the repository (`"!docs/images"`), and the documentation site
//     shows each element live;
//   - holds no test or test snapshot (`"!src/**/*.test.ts"`, `"!src/**/__snapshots__"`);
//   - depends on no `file:` or `workspace:` path, and on the other two packages
//     at exactly its own version (the three versions move together);
//   - has no `source` export condition, which serves the workspace only.
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, join } from 'node:path';
import { pack } from './tarballs.mjs';

const IMAGE = /\.(png|webp|jpe?g|gif|svg|avif|ico)$/i;
/** A test or a test's snapshot: the repository's, not the package's. */
const TEST = /\.test\.[cm]?[jt]s$|\/__snapshots__\//;
const FIELDS = ['dependencies', 'peerDependencies', 'optionalDependencies'];

const tar = (args) => {
  const r = spawnSync('tar', args, { encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 });
  if (r.status !== 0) throw new Error(`tar ${args.join(' ')} failed\n${r.stdout}${r.stderr}`);
  return r.stdout;
};

/** `<count> <label>: <the first five>, ...` for the files `found`; none when there are none. */
function listed(label, found) {
  if (!found.length) return [];
  const more = found.length > 5 ? ', ...' : '';
  return [`${found.length} ${label}: ${found.slice(0, 5).join(', ')}${more}`];
}

/** The dependencies of `manifest` that a registry cannot install: a path, or one of the packages `names` at another version than its own. */
function dependencyProblems(manifest, names) {
  const found = [];
  for (const field of FIELDS) {
    for (const [name, spec] of Object.entries(manifest[field] ?? {})) {
      if (/^(file|workspace|link):/.test(spec)) found.push(`${field}.${name} is ${spec}`);
      else if (names.has(name) && spec !== manifest.version) found.push(`${field}.${name} is ${spec}, not ${manifest.version}`);
    }
  }
  return found;
}

/** What is wrong with a tarball that holds `files` and `manifest`; `names` are the packages packed with it. */
function problems(files, manifest, names) {
  const images = files.filter((p) => IMAGE.test(p));
  const tests = files.filter((p) => TEST.test(p));
  const conditions = Object.values(manifest.exports ?? {}).filter((v) => typeof v === 'object' && v !== null && 'source' in v);
  return [
    ...listed('images', images),
    ...listed('test files', tests),
    ...dependencyProblems(manifest, names),
    ...(conditions.length ? [`${conditions.length} exports keep the source condition`] : []),
  ];
}

let stage;
let tarballs = process.argv.slice(2);
if (tarballs.length === 0) {
  stage = mkdtempSync(join(tmpdir(), 'contraagent-packed-'));
  tarballs = pack({ out: stage, registry: true });
}

let failed = false;
try {
  const manifests = tarballs.map((file) => JSON.parse(tar(['-xzOf', file, 'package/package.json'])));
  const names = new Set(manifests.map((m) => m.name));
  tarballs.forEach((file, i) => {
    const manifest = manifests[i];
    const files = tar(['-tzf', file])
      .split('\n')
      .filter((p) => p && !p.endsWith('/'));
    const found = problems(files, manifest, names);
    const kB = `${Math.round(statSync(file).size / 1000)} kB`;
    if (found.length) {
      console.log(`✕ ${manifest.name} (${basename(file)}): ${found.join('; ')}`);
      failed = true;
    } else {
      console.log(`✓ ${manifest.name}: ${files.length} files, ${kB} packed, no images or tests, registry dependencies`);
    }
  });
} finally {
  if (stage) rmSync(stage, { recursive: true, force: true });
}
if (failed) process.exit(1);
