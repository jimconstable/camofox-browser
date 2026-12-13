import { spawnSync } from 'child_process';
import fs from 'fs';
import os from 'os';
import path from 'path';
import { fileURLToPath } from 'url';

// Refusal paths of the root -> non-root data migration. The successful copy
// needs root (it chowns the copy), so it is exercised in the built image; see
// docs/non-root-data-migration.md. None of these cases may touch SRC, and none
// may write into DST.

const script = path.join(path.dirname(fileURLToPath(import.meta.url)), 'migrate-root-data-dir.sh');
const isRoot = typeof process.getuid === 'function' && process.getuid() === 0;

function run(...args) {
  return spawnSync('sh', [script, ...args], { encoding: 'utf8' });
}

function listTree(dir) {
  return fs.readdirSync(dir, { recursive: true }).map(String).sort();
}

describe('migrate-root-data-dir.sh refusals', () => {
  let tmp;
  let src;
  let dst;

  beforeEach(() => {
    tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'camofox-migrate-'));
    src = path.join(tmp, 'src');
    dst = path.join(tmp, 'dst');
    fs.mkdirSync(path.join(src, 'profiles', 'abc'), { recursive: true });
    fs.writeFileSync(path.join(src, 'profiles', 'abc', 'storage-state.json'), '{"cookies":[],"origins":[]}');
    fs.mkdirSync(dst);
  });

  afterEach(() => {
    for (const p of [src, path.join(src, 'profiles'), path.join(src, 'profiles', 'abc')]) {
      try { fs.chmodSync(p, 0o755); } catch {}
    }
    fs.rmSync(tmp, { recursive: true, force: true });
  });

  test('usage error without both directories', () => {
    expect(run(src).status).toBe(2);
  });

  test('missing source exits 3 and writes nothing', () => {
    const r = run(path.join(tmp, 'nope'), dst);
    expect(r.status).toBe(3);
    expect(r.stderr).toMatch(/does not exist/);
    expect(listTree(dst)).toEqual([]);
  });

  test('non-empty destination exits 4 and is left as it was', () => {
    fs.writeFileSync(path.join(dst, 'keep.txt'), 'existing');
    const r = run(src, dst);
    expect(r.status).toBe(4);
    expect(r.stderr).toMatch(/not empty/);
    expect(listTree(dst)).toEqual(['keep.txt']);
    expect(fs.readFileSync(path.join(dst, 'keep.txt'), 'utf8')).toBe('existing');
  });

  (isRoot ? test.skip : test)('unreadable source entry exits 3 before copying', () => {
    fs.chmodSync(path.join(src, 'profiles', 'abc'), 0o000);
    const r = run(src, dst);
    expect(r.status).toBe(3);
    expect(r.stderr).toMatch(/unreadable/);
    expect(listTree(dst)).toEqual([]);
  });

  (isRoot ? test.skip : test)('non-root caller exits 5 and writes nothing', () => {
    const r = run(src, dst);
    expect(r.status).toBe(5);
    expect(listTree(dst)).toEqual([]);
    expect(listTree(src)).toEqual(['profiles', 'profiles/abc', 'profiles/abc/storage-state.json']);
  });
});
