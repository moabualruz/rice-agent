#!/usr/bin/env node
// Weekly package versions without an app or a key, in two steps with different rights.
//
// resolve  runs what comes from outside (Renovate, npm, go) and needs read rights only. It leaves a difference and a summary.
// check    runs nothing from outside. It takes that difference as data and accepts new versions in manifests and lock files,
//          and nothing else. The step with write rights pushes only what this command put into the index.
import { execFileSync, spawnSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { renameSync, existsSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, dirname, isAbsolute, join, resolve as absolute } from 'node:path';

const RENOVATE = '44.264.1';
const PUBLIC = 'https://registry.npmjs.org/';
const MAX_PATCH = 20 * 1024 * 1024;
const usage = `Usage: dep-updates resolve --out DIR [--report FILE]
       dep-updates check PATCH [--report-to FILE] [--dry-run]

resolve   look up new versions, write the small ones into package.json, go.mod and their lock files,
          and leave DIR/deps.patch and DIR/summary.md. Major versions are only listed. Needs a clean checkout.
          Publish the summary first and the patch last, each by rename.
          Left out, with the reason: runtime dependencies of a package with an identity script, and what the
          package.json at the top lists under depUpdates.alone, as {"NAME or @SCOPE/*": "REASON"}.
check     put PATCH into the index of a clean checkout, if it holds new versions in manifests and lock files
          and nothing else. Refusal after applying a patch reverses only that patch.
          Only small steps upwards; the same version keeps its content. Refuses all the rest.

Options:
  --out DIR       where the result goes; outside the repository
  --report FILE   use this Renovate report instead of a new one
  --report-to FILE  write the new packages and versions there for the reviewer, those with an install script first
  --dry-run       check only, leave the index as it was

Environment: NPM_CONFIG_REGISTRY, a registry that also has the private packages. Its address never reaches a lock file.
Exit codes: 0 done, also when nothing is new; 1 refused; 2 usage; 3 a program is missing or failed.
Example: dep-updates resolve --out "$RUNNER_TEMP/deps"
`;

// Folders whose content comes from another repository: at the top, and at any depth.
const FOREIGN = ['contracts', 'vendor', 'mods', 'fixtures', 'release', 'release-packages'];
const FOREIGN_ANYWHERE = ['node_modules', 'testdata', 'templates', 'template'];
const isForeign = (file) => { const parts = file.split('/').slice(0, -1); return FOREIGN.includes(parts[0]) || parts.some((p) => FOREIGN_ANYWHERE.includes(p)); };

// The rules stand here and not in each repository, so they are the same everywhere.
const config = {
  timezone: 'UTC',
  rangeStrategy: 'pin',
  minimumReleaseAge: '5 days', // against bad releases
  internalChecksFilter: 'strict',
  osvVulnerabilityAlerts: true,
  enabledManagers: ['npm', 'gomod'],
  // What comes from another repository is updated there.
  ignorePaths: [...FOREIGN.map((d) => `${d}/**`), ...FOREIGN_ANYWHERE.map((d) => `**/${d}/**`)],
  packageRules: [
    // Private Go modules are not asked for at a public server.
    { matchManagers: ['gomod'], matchPackageNames: ['github.com/moabualruz/**'], enabled: false },
    // React Native and Expo move only together, with the versions Expo names.
    { matchManagers: ['npm'], matchPackageNames: ['react', 'react-dom', 'react-test-renderer', 'react-native', 'react-native-*', '@react-native/**', '@react-native-community/**', '@shopify/flash-list', 'expo', 'expo-*', '@expo/**', 'jest-expo'], enabled: false },
    // Named in several places that have to agree.
    { matchDepNames: ['go', 'toolchain', 'node', 'npm'], enabled: false },
    { matchPackageNames: ['@moabualruz/**'], minimumReleaseAge: null },
  ],
};

const VERSION = /^([~^]?)(\d+)\.(\d+)\.(\d+)$/;
// The only step this job may make: up, within the same major version, and below 1.0 within the same minor one.
function isSmallStep(from, to, sameMinor = true) {
  const [a, b] = [VERSION.exec(from ?? ''), VERSION.exec(to ?? '')];
  if (!a || !b || a[1] !== b[1] || a[2] !== b[2] || (a[2] === '0' && sameMinor && a[3] !== b[3])) return false;
  return Number(b[3]) > Number(a[3]) || (b[3] === a[3] && Number(b[4]) > Number(a[4]));
}
const NPM_SECTIONS = ['dependencies', 'devDependencies', 'optionalDependencies', 'overrides'];

class Refused extends Error {}
class Failed extends Error {}
const refuse = (text) => { throw new Refused(text); };
const git = (...args) => execFileSync('git', ['-c', 'core.hooksPath=/dev/null', '-c', 'core.quotePath=false', ...args], { encoding: 'utf8', maxBuffer: 256 * 1024 * 1024 });
const lines = (text) => text.split('\n').filter(Boolean);

function run(program, args, options = {}) {
  // Nothing that comes from outside gets a credential of the run.
  const env = Object.fromEntries(Object.entries({ ...process.env, ...options.env }).filter(([name]) => !/TOKEN|SECRET|PASSWORD|_KEY$|^ACTIONS_/i.test(name)));
  const done = spawnSync(program, args, { cwd: options.cwd, env, encoding: 'utf8', maxBuffer: 256 * 1024 * 1024 });
  if (done.error) throw new Failed(`${program} did not start: ${done.error.code}`);
  if (done.status !== 0) throw new Failed(`${program} ${args[0]} ended with ${done.status}\n${clean(`${done.stdout}\n${done.stderr}`).trim().split('\n').slice(-25).join('\n')}`);
  return done.stdout;
}
// Text that may stand in a public log: no address of our network and no path of a private registry.
// Four numbers, because versions have three.
const PRIVATE = /(?<![\w.-])(?:(?:10|127)\.\d{1,3}|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7])|192\.168|172\.(?:1[6-9]|2\d|3[01]))(?:\.\d{1,3}){2}(?![\w.-])/;
function clean(text) {
  const own = process.env.NPM_CONFIG_REGISTRY;
  return (own && own !== PUBLIC ? text.replaceAll(own, 'REGISTRY/') : text).replace(new RegExp(`https?://${PRIVATE.source}[^\\s"']*`, 'g'), 'ADDRESS').replace(new RegExp(PRIVATE.source, 'g'), 'ADDRESS');
}

// A minor version of the formatter writes the sources differently, so it is a change of its own.
// Below 1.0 a minor version may break. The packages of the Go project never leave 0.x and keep their promises.
const isMajor = (name, from, type) => type === 'major' || (type === 'minor' && (name === '@biomejs/biome' || (/^[~^=]*v?0\./.test(from ?? '') && !name.startsWith('golang.org/x/'))));

function plan(report) {
  const taken = [], held = new Map(), skipped = [];
  const alone = new Map(existsSync('package.json') ? Object.entries(JSON.parse(readFileSync('package.json', 'utf8')).depUpdates?.alone ?? {}) : []);
  for (const file of git('ls-files', '-z', '--', 'package.json', '*/package.json').split('\0')) {
    if (!file || isForeign(file) || !lstatSync(file).isFile()) continue;
    const pkg = JSON.parse(readFileSync(file, 'utf8'));
    if (typeof pkg.scripts?.identity !== 'string') continue;
    for (const name of Object.keys(pkg.dependencies ?? {})) alone.set(name, `part of the identity of ${file}`);
  }
  for (const repository of Object.values(report.repositories ?? {})) {
    if (repository.problems?.some((p) => p.level >= 50)) throw new Failed('Renovate reports an error');
    for (const [manager, files] of Object.entries(repository.packageFiles ?? {})) for (const file of files) for (const dep of file.deps ?? []) {
      if (dep.skipReason) continue;
      const name = dep.packageName ?? dep.depName, from = dep.currentVersion ?? dep.currentValue;
      for (const w of dep.warnings ?? []) skipped.push(`${name}: ${w.message}`);
      // The same text as before means that the range takes the new version already.
      const updates = (dep.updates ?? []).filter((u) => ['major', 'minor', 'patch', 'pin'].includes(u.updateType) && u.newValue !== dep.currentValue);
      for (const u of updates) if (u.updateType !== 'pin' && isMajor(name, dep.currentValue, u.updateType)) held.set(`${name} ${from} -> ${u.newVersion}`, true);
      const small = updates.filter((u) => u.updateType !== 'pin' && !isMajor(name, dep.currentValue, u.updateType)).at(-1);
      if (!small || (manager === 'npm' && !(NPM_SECTIONS.includes(dep.depType) && isSmallStep(dep.currentValue, small.newValue)))) continue;
      const why = manager === 'npm' ? alone.get(name) ?? alone.get(`${name.split('/')[0]}/*`) : undefined;
      if (why !== undefined) { skipped.push(`${name} ${from} -> ${small.newVersion}: ${why}, change it on its own`); continue; }
      taken.push({ manager, file: file.packageFile, section: dep.depType, key: dep.depName, name, from, old: dep.currentValue, value: small.newValue, to: small.newVersion });
    }
  }
  return { taken, held: [...held.keys()].sort(), skipped: [...new Set(skipped)].sort() };
}

// Puts a new version into one section of a package.json and leaves every other byte as it is. A peer version that is a range
// says what a package can live with, which a newer version does not change; an exact one moves with the others.
function setVersion(text, section, key, old, value) {
  const whole = JSON.parse(text), end = text.slice(text.trimEnd().length);
  if (JSON.stringify(whole) + end === text) { // written on one line
    const visit = (part) => { for (const name of Object.keys(part ?? {})) { if (name === key && part[name] === old) part[name] = value; else if (typeof part[name] === 'object') visit(part[name]); } };
    visit(whole[section]);
    return JSON.stringify(whole) + end;
  }
  const start = new RegExp(`^  ${JSON.stringify(section)}: \\{$`, 'm').exec(text);
  if (!start) return text;
  const from = start.index, to = text.indexOf('\n  }', from), at = `${JSON.stringify(key)}: ${JSON.stringify(old)}`;
  return text.slice(0, from) + text.slice(from, to).replaceAll(at, () => `${JSON.stringify(key)}: ${JSON.stringify(value)}`) + text.slice(to);
}

function writeVersion(t) {
  const says = (version) => { // overrides can be nested
    const visit = (part) => Object.entries(part ?? {}).some(([name, v]) => (name === t.key && v === version) || (typeof v === 'object' && visit(v)));
    return visit(JSON.parse(readFileSync(t.file, 'utf8'))[t.section]);
  };
  if (says(t.old)) {
    let text = setVersion(readFileSync(t.file, 'utf8'), t.section, t.key, t.old, t.value);
    for (const section of ['overrides', ...(/^\d/.test(t.old) ? ['peerDependencies'] : [])]) text = setVersion(text, section, t.key, t.old, t.value);
    writeFileSync(t.file, text);
  }
  if (says(t.old) || !says(t.value)) throw new Failed(`${t.file}: ${t.key} could not be set`);
}

// One package that does not fit must not keep the others out. When npm refuses all of them together, the halves are tried on
// top of what fits already, down to the ones that npm refuses. Those get a second chance, since some fit only in company.
function fitting(lock, list) {
  const path = join(lock, 'package-lock.json'), own = process.env.NPM_CONFIG_REGISTRY;
  const files = [...new Set([path, ...list.map((t) => t.file)])], taken = [], why = new Map();
  const attempt = (part) => {
    const before = files.map((file) => readFileSync(file, 'utf8'));
    try {
      for (const t of part.flat()) writeVersion(t);
      // --ignore-scripts: no code of a package runs, not even here.
      run('npm', ['install', '--package-lock-only', '--ignore-scripts', '--no-audit', '--no-fund'], { cwd: lock });
      if (own && own !== PUBLIC) writeFileSync(path, readFileSync(path, 'utf8').replaceAll(own.replace(/\/?$/, '/'), PUBLIC));
      taken.push(...part.flat());
      return [];
    } catch (error) {
      files.forEach((file, i) => writeFileSync(file, before[i]));
      const code = /npm error code (E[A-Z]+)/.exec(error.message)?.[1];
      // Anything else, such as no network, says nothing about a package.
      if (!['ERESOLVE', 'EBADENGINE', 'ETARGET', 'EOVERRIDE', 'EBADPLATFORM'].includes(code)) throw error;
      if (part.length > 1) { const half = part.length >> 1; return [...attempt(part.slice(0, half)), ...attempt(part.slice(half))]; }
      for (const t of part[0]) why.set(t, code);
      return part;
    }
  };
  // The packages of one family have the same versions and move together.
  const units = [...Map.groupBy(list, (t) => `${t.name.startsWith('@') ? t.name.split('/')[0] : t.name} ${t.from} ${t.to}`).values()];
  let left = attempt(units);
  if (left.length > 1) left = attempt(left);
  return { taken, left: left.flat().map((t) => ({ t, why: `does not fit (${why.get(t)})` })) };
}

function lockOf(file) { // the lock file that covers this package.json: its own folder or a workspace root above
  for (let dir = dirname(file); ; dir = dirname(dir)) {
    if (existsSync(join(dir, 'package-lock.json'))) return dir;
    if (dir === '.') return undefined;
  }
}

function publish(path, data) {
  const temp = `${path}.${randomUUID()}.tmp`;
  writeFileSync(temp, data, { flag: 'wx' });
  try {
    renameSync(temp, path);
  } finally {
    rmSync(temp, { force: true });
  }
}

function resolve(out, reportFile) {
  if (git('status', '--porcelain') !== '') refuse('the checkout is not clean');
  if (absolute(out).startsWith(`${git('rev-parse', '--show-toplevel').trim()}/`)) refuse('--out lies inside the repository');
  mkdirSync(out, { recursive: true });
  const work = mkdtempSync(join(tmpdir(), 'dep-updates-'));
  try {
    let report = reportFile;
    if (!report) {
      report = join(work, 'report.json');
      const own = process.env.NPM_CONFIG_REGISTRY;
      writeFileSync(join(work, 'config.json'), JSON.stringify(own && own !== PUBLIC ? { ...config, npmrc: `@moabualruz:registry=${own}` } : config));
      run('npx', ['--yes', `renovate@${RENOVATE}`, '--platform=local', '--dry-run=full', '--require-config=ignored', '--report-type=file', `--report-path=${report}`], { env: { RENOVATE_CONFIG_FILE: join(work, 'config.json'), RENOVATE_BASE_DIR: join(work, 'base'), LOG_LEVEL: 'warn' } });
    }
    const found = plan(JSON.parse(readFileSync(report, 'utf8')));
    const locks = new Map(), modules = new Map(), done = [];
    for (const t of found.taken) {
      if (t.manager === 'gomod') { modules.set(t.file, [...(modules.get(t.file) ?? []), t]); continue; }
      const lock = lockOf(t.file);
      if (lock === undefined) { found.skipped.push(`${t.file}: no package-lock.json covers it`); continue; }
      locks.set(lock, [...(locks.get(lock) ?? []), t]);
    }
    for (const [lock, list] of locks) {
      const { taken, left } = fitting(lock, list);
      done.push(...taken);
      for (const { t, why } of left) found.skipped.push(`${t.name} ${t.from} -> ${t.to}: ${why}`);
    }
    for (const [file, list] of modules) {
      const env = { GOFLAGS: '-mod=mod', GOPRIVATE: 'github.com/moabualruz/*', GOTOOLCHAIN: 'local' }, cwd = dirname(file);
      for (const t of list) {
        // An earlier one may have brought a newer version already, and "go get" would take that back.
        const now = run('go', ['list', '-m', '-f', '{{.Version}}', t.name], { cwd, env }).trim();
        if (!newer(t.to, now)) { found.skipped.push(`${t.name}: ${now} is needed by another module`); continue; }
        run('go', ['get', `${t.name}@${t.to}`], { cwd, env }); done.push(t);
      }
      run('go', ['mod', 'tidy'], { cwd, env });
    }
    const patch = git('diff', '--binary', '--no-ext-diff', '--no-renames');
    const list = (items) => (items.length ? items.map((i) => `- ${i}`).join('\n') : '- none');
    const small = [...new Set(done.map((t) => `${t.name} ${t.from} -> ${t.to}`))].sort();
    publish(join(out, 'summary.md'), clean(`### Small versions in this difference (${small.length})\n\n${list(small)}\n\n### Major versions, each needs a decision (${found.held.length})\n\n${list(found.held)}\n\n### Left out\n\n${list([...new Set(found.skipped)])}\n`));
    publish(join(out, 'deps.patch'), patch);
    console.log(patch === '' ? 'dep-updates: nothing is new' : `dep-updates: ${small.length} small versions, ${found.held.length} major ones only listed`);
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
}

// Only for plain versions, which is all Go gives here besides pseudo versions; those have the time in front of the commit.
function newer(a, b) {
  const parts = (v) => v.replace(/^v/, '').replace(/\+.*$/, '').split(/[.-]/).map((x) => (/^\d+$/.test(x) ? Number(x) : x));
  const [x, y] = [parts(a), parts(b)];
  for (let i = 0; i < 3; i++) if (x[i] !== y[i]) return x[i] > y[i];
  if (x.length === 3 || y.length === 3) return x.length === 3 && y.length > 3;
  return String(x.slice(3)) > String(y.slice(3));
}

// ---- check: everything below takes the difference for hostile, since the step that made it ran foreign programs. ----

const SECTIONS = ['dependencies', 'devDependencies', 'optionalDependencies', 'peerDependencies', 'overrides'];
const NAME = /^(?:@[a-z0-9~-][a-z0-9._~-]*\/)?[a-zA-Z0-9~-][a-zA-Z0-9._~-]*$/;
const LOCK_VERSION = /^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$/;
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
const keep = (entry, names) => Object.fromEntries(names.filter((n) => entry[n] !== undefined).map((n) => [n, entry[n]]));
const parse = (file, text) => {
  // A repeated key could show one value here and another one to npm.
  const value = JSON.parse(text);
  if (value === null || typeof value !== 'object' || Array.isArray(value)) refuse(`${file} is no object`);
  return value;
};

// The dependency sections of one package: the same names, and every other version is a small step.
function checkSections(where, old, now) {
  const visit = (place, a, b) => {
    if (same(a, b)) return;
    if (typeof a === 'string' && typeof b === 'string') { if (!isSmallStep(a, b)) refuse(`${place}: ${show(a)} to ${show(b)} is no small step`); return; }
    if (!a || !b || typeof a !== 'object' || typeof b !== 'object' || !same(Object.keys(a), Object.keys(b))) refuse(`${place} has other names than before`);
    for (const key of Object.keys(a)) visit(`${place} ${show(key)}`, a[key], b[key]);
  };
  for (const key of SECTIONS) visit(`${where}: ${key}`, old[key], now[key]);
}
// Text of the difference that goes into a log or a pull request: nothing that could be a command or a link.
const show = (text) => String(text).replace(/[^\w@/.^~+-]/g, '?').slice(0, 120);

function checkManifest(file, before, after) {
  const old = parse(file, before), now = parse(file, after);
  if (!same(Object.keys(old), Object.keys(now))) refuse(`${file}: other entries than before`);
  for (const key of Object.keys(old)) if (!SECTIONS.includes(key) && !same(old[key], now[key])) refuse(`${file}: ${show(key)} was changed`);
  checkSections(file, old, now);
  // Only the text of the versions may differ, so that no repeated key hides behind what JSON.parse returns.
  const plain = (text) => text.replace(/"[~^]?\d+\.\d+\.\d+"/g, '""');
  if (plain(before) !== plain(after)) refuse(`${file}: more than versions was changed`);
}

// What decides which code is installed and run. npm also moves marks such as "peer" and "dev", which decide nothing here.
const CONTENT = ['name', 'version', 'integrity', 'link', 'inBundle', 'bin', 'hasInstallScript', 'dependencies', 'optionalDependencies', 'peerDependencies', 'peerDependenciesMeta', 'bundleDependencies'];
const nameOf = (path, entry) => entry.name ?? path.slice(path.lastIndexOf('node_modules/') + 13);

function checkLock(file, before, after, notes) {
  const old = parse(file, before), now = parse(file, after);
  // npm writes this text itself, byte for byte; a repeated key or anything else that JSON.parse hides would be lost here.
  if (`${JSON.stringify(now, null, 2)}\n` !== after && JSON.stringify(now) !== after.trimEnd()) refuse(`${file} is not as npm writes it`);
  if (![2, 3].includes(old.lockfileVersion) || !now.packages || typeof now.packages !== 'object') refuse(`${file} has no packages`);
  if (old.dependencies || now.dependencies) refuse(`${file} has the old section dependencies`);
  const top = ({ packages, ...rest }) => rest;
  if (!same(top(old), top(now))) refuse(`${file}: the head was changed`);

  const known = new Map(), names = new Map(); // names: the newest version of each before
  for (const [path, entry] of Object.entries(old.packages)) if (path.includes('node_modules/') && !entry.link) {
    const name = path.slice(path.lastIndexOf('node_modules/') + 13);
    if (!names.has(name) || newer(entry.version, names.get(name))) names.set(name, entry.version);
    if (entry.integrity) known.set(`${nameOf(path, entry)}@${entry.version}`, entry);
  }
  for (const [path, entry] of Object.entries(now.packages)) {
    const was = old.packages[path];
    if (!path.includes('node_modules/')) { // the repository's own packages
      if (!was) refuse(`${file}: ${show(path)} is new`);
      const own = (e) => { const { peer, dev, optional, devOptional, ...rest } = e; for (const k of SECTIONS) delete rest[k]; return rest; };
      if (!same(own(was), own(entry))) refuse(`${file}: the entry of ${show(path) || 'the project'} was changed`);
      checkSections(`${file} ${show(path)}`, was, entry);
      continue;
    }
    if (was && same(keep(was, [...CONTENT, 'resolved']), keep(entry, [...CONTENT, 'resolved']))) continue;
    const at = `${file}: ${show(path)}`;
    if (path.startsWith('/') || path.includes('\\') || path.split('/').some((p) => p === '' || p === '.' || p === '..')) refuse(`${at} lies outside`);
    if (entry.link || was?.link) refuse(`${at} is a link`);
    const place = path.slice(path.lastIndexOf('node_modules/') + 13), name = nameOf(path, entry), version = entry.version;
    if (!NAME.test(place) || !NAME.test(name) || !LOCK_VERSION.test(version ?? '')) refuse(`${at} has no usable name or version`);
    // Another name than the folder is an alias. A package that was there under its own name may not become one.
    if (name !== place && was?.name !== name && names.has(place)) refuse(`${at} became another package`);
    if (entry.inBundle) { // comes inside the package around it, which is judged itself
      if (path.indexOf('node_modules/') === path.lastIndexOf('node_modules/') || entry.resolved || entry.integrity) refuse(`${at} is in no package`);
      if (!was) notes.push({ name, version, script: Boolean(entry.hasInstallScript), how: 'new' });
      continue;
    }
    if (!/^sha512-[A-Za-z0-9+/]{86}==$/.test(entry.integrity ?? '')) refuse(`${at} has no SHA-512`);
    const wanted = `${PUBLIC}${name}/-/${name.split('/').pop()}-${version.replace(/\+.*$/, '')}.tgz`;
    const before = known.get(`${name}@${version}`);
    if (entry.resolved !== wanted && !(entry.resolved === undefined && before && before.resolved === undefined)) refuse(`${at} does not come from its place in the public registry`);
    if (before) { // the same version is the same content
      if (!same(keep(before, CONTENT), keep(entry, CONTENT))) refuse(`${at}: version ${show(version)} was there before with other content`);
    } else notes.push({ name, version, script: Boolean(entry.hasInstallScript), how: !names.has(place) ? 'new' : newer(names.get(place), version) ? 'older' : 'new version' });
  }

  // The versions behind the repository's own dependencies move as in package.json. Those further down may also go back.
  const find = (packages, from, name) => { for (let dir = from; ; dir = dir.includes('/') ? dir.slice(0, dir.lastIndexOf('/')) : '') { const entry = packages[`${dir ? `${dir}/` : ''}node_modules/${name}`]; if (entry || dir === '') return entry; } };
  for (const [path, entry] of Object.entries(now.packages)) if (!path.includes('node_modules/')) for (const name of new Set(SECTIONS.slice(0, 3).flatMap((k) => Object.keys(entry[k] ?? {})))) {
    const [a, b] = [find(old.packages, path, name), find(now.packages, path, name)];
    if (a && !b) refuse(`${file}: ${show(name)} is gone`);
    if (a && b && a.version !== b.version && !isSmallStep(a.version, b.version)) refuse(`${file}: ${show(name)} ${show(a.version)} to ${show(b.version)} is no small step`);
  }
}

function modules(file, text) { // go.mod as its versions and everything else
  const found = new Map(), rest = [];
  for (const line of lines(text).map((l) => l.trim())) {
    const m = /^(?:require )?([a-z0-9][\w.~-]*\.[\w~-]+(?:\/[\w.~-]+)*) (v\d+\.\d+\.\d+[\w.+-]*)( \/\/ indirect)?$/.exec(line);
    if (!m) { if (line !== 'require (' && line !== ')') rest.push(line); continue; }
    if (found.has(m[1])) refuse(`${file} names ${show(m[1])} twice`);
    found.set(m[1], { version: m[2], indirect: Boolean(m[3]) });
  }
  return { found, rest };
}

function checkModule(file, before, after, notes) {
  const old = modules(file, before), now = modules(file, after);
  // replace, exclude, go and toolchain stay as they are.
  if (!same(old.rest, now.rest)) refuse(`${file}: more than versions was changed`);
  for (const [name, m] of now.found) {
    const was = old.found.get(name);
    if (!was) { if (!m.indirect) refuse(`${file}: ${show(name)} is new`); notes.push({ name, version: m.version, how: 'new' }); continue; }
    if (was.version === m.version) continue;
    const plain = (v) => v.replace(/^v/, '').replace(/\+incompatible$/, '');
    const small = m.indirect ? newer(m.version, was.version) && m.version.split('.')[0] === was.version.split('.')[0] : isSmallStep(plain(was.version), plain(m.version), !name.startsWith('golang.org/x/'));
    if (!small) refuse(`${file}: ${show(name)} ${show(was.version)} to ${show(m.version)} is no small step`);
    if (name.startsWith('github.com/moabualruz/')) refuse(`${file}: ${show(name)} is our own module`);
  }
}

function checkSums(file, before, after) {
  const read = (text) => { const sums = new Map(); for (const line of lines(text)) { const m = /^(\S+ v\S+) (h1:[A-Za-z0-9+/]{43}=)$/.exec(line) ?? refuse(`${file}: a line is no checksum`); if (sums.has(m[1]) && sums.get(m[1]) !== m[2]) refuse(`${file}: ${show(m[1])} has two checksums`); sums.set(m[1], m[2]); } return sums; };
  const old = read(before);
  for (const [what, sum] of read(after)) {
    if (old.has(what)) { if (old.get(what) !== sum) refuse(`${file}: ${show(what)} has another checksum than before`); continue; }
    // Go compares every public module with its open checksum database, but not a private one.
    if (what.startsWith('github.com/moabualruz/')) refuse(`${file}: ${show(what)} is our own module`);
  }
}

// For the reviewer: what nobody could judge from the difference alone.
function describe(notes) {
  const unique = [...new Map(notes.map((n) => [`${n.name}@${n.version}`, n])).values()].sort((a, b) => Number(b.script ?? 0) - Number(a.script ?? 0) || (a.name < b.name ? -1 : 1));
  const part = (title, list) => `### ${title} (${list.length})\n\n${list.length ? list.map((n) => `- \`${show(n.name)}\` ${show(n.version)}`).join('\n') : '- none'}\n`;
  return [part('Runs a script when it is installed, as the lock file says', unique.filter((n) => n.script)), part('New packages and modules, read these', unique.filter((n) => !n.script && n.how === 'new')), part('Older than what was there, read these', unique.filter((n) => !n.script && n.how === 'older')), part('New versions', unique.filter((n) => !n.script && n.how === 'new version'))].join('\n');
}

function check(patch, dryRun, reportTo) {
  if (git('status', '--porcelain') !== '') refuse('the checkout is not clean');
  const info = lstatSync(patch);
  if (!info.isFile() || info.size > MAX_PATCH) refuse('the difference is no plain file or too large');
  if (info.size === 0) { console.log('dep-updates: nothing is new'); return; }
  const input = readFileSync(patch);
  const apply = (...args) => spawnSync('git', ['-c', 'core.hooksPath=/dev/null', 'apply', '--index', '--whitespace=nowarn', ...args], { input });
  if (apply().status !== 0) refuse('the difference does not fit this commit');
  let good = false;
  try {
    const kinds = { 'package.json': checkManifest, 'package-lock.json': checkLock, 'go.mod': checkModule, 'go.sum': checkSums }, notes = [];
    const changes = lines(git('diff', '--cached', '--raw', '--no-renames', '--abbrev=40'));
    for (const change of changes) {
      const [, oldMode, mode, kind, file] = /^:(\d+) (\d+) \w+ \w+ (\w)\t(.*)$/.exec(change) ?? refuse('a change of an unknown form');
      if (kind !== 'M' || oldMode !== '100644' || mode !== '100644') refuse(`${show(file)}: only existing plain files may change`);
      const judge = Object.hasOwn(kinds, basename(file)) ? kinds[basename(file)] : refuse(`${show(file)} is no manifest and no lock file`);
      if (isForeign(file)) refuse(`${show(file)} comes from another repository`);
      const before = git('show', `HEAD:${file}`), after = git('show', `:${file}`);
      const known = new Set(lines(before));
      if (lines(after).some((l) => !known.has(l) && PRIVATE.test(l))) refuse(`${file} names a private address`);
      judge(file, before, after, notes);
    }
    if (reportTo) writeFileSync(reportTo, describe(notes));
    good = true;
    console.log(`dep-updates: accepted, ${changes.length} files`);
  } finally {
    if ((!good || dryRun) && apply('--reverse').status !== 0) {
      throw new Error('could not undo the applied difference; inspect the index and working tree');
    }
  }
}

function main(args) {
  const [command, ...rest] = args;
  if (command === '--help' || command === '-h') { process.stdout.write(usage); return 0; }
  const wrong = () => { process.stderr.write(usage); return 2; };
  try {
    if (command === 'resolve') {
      const options = {};
      for (let i = 0; i < rest.length; i += 2) { if (!['--out', '--report'].includes(rest[i]) || !rest[i + 1]) return wrong(); options[rest[i].slice(2)] = rest[i + 1]; }
      if (!options.out) return wrong();
      const [out, report] = [options.out, options.report].map((p) => p && (isAbsolute(p) ? p : absolute(p)));
      process.chdir(git('rev-parse', '--show-toplevel').trim());
      resolve(out, report);
    } else if (command === 'check') {
      const dry = rest.includes('--dry-run'), left = rest.filter((a) => a !== '--dry-run'), at = left.indexOf('--report-to');
      const reportTo = at < 0 ? undefined : left.splice(at, 2)[1];
      if ((at >= 0 && !reportTo) || left.length !== 1 || left[0].startsWith('-')) return wrong();
      const patch = absolute(left[0]), target = reportTo && absolute(reportTo);
      process.chdir(git('rev-parse', '--show-toplevel').trim());
      check(patch, dry, target);
    } else return wrong();
    return 0;
  } catch (error) {
    if (error instanceof Refused) { console.error(`dep-updates: refused: ${error.message}`); return 1; }
    console.error(`dep-updates: ${clean(String(error.message ?? error))}`);
    return 3;
  }
}
process.exitCode = main(process.argv.slice(2));
