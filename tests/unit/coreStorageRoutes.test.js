// Behavioural regressions for the core storage routes in server.js, run against
// the exact route source composed with the real export handler, persistence
// plugin and page-lease helpers (synthetic state only).
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import vm from 'node:vm';
import { EventEmitter } from 'node:events';
import { createStorageStateExportHandler } from '../../lib/storage-state.js';
import { register as registerPersistence } from '../../plugins/persistence/index.js';
import { getUserPersistencePaths } from '../../lib/persistence.js';
import {
  acquirePageLease, setLeasedPage, releasePageLease, hasActivePageLeases,
} from '../../lib/page-lease.js';

const serverSource = await fs.readFile(path.resolve(process.cwd(), 'server.js'), 'utf8');

function routeSource(startMarker, endMarker) {
  const start = serverSource.indexOf(startMarker);
  const end = serverSource.indexOf(endMarker, start);
  if (start < 0 || end < 0) throw new Error(`route source not found: ${startMarker}`);
  return serverSource.slice(start, end);
}

function makeEvents() {
  const events = new EventEmitter();
  events.emitAsync = async (name, payload) => {
    for (const fn of events.listeners(name)) await fn(payload);
  };
  return events;
}

function response() {
  return {
    statusCode: 200,
    status(n) { this.statusCode = n; return this; },
    json(v) { this.body = v; return this; },
  };
}

function loadRoutes(sandbox, startMarker, endMarker) {
  const routes = new Map();
  const app = {
    get: (p, ...h) => routes.set(`GET ${p}`, h.at(-1)),
    post: (p, ...h) => routes.set(`POST ${p}`, h.at(-1)),
  };
  vm.runInNewContext(routeSource(startMarker, endMarker), {
    app,
    authMiddleware: () => () => {},
    express: { json: () => () => {} },
    URL,
    log: () => {},
    normalizeUserId: String,
    ...sandbox,
  });
  return routes;
}

const STORAGE_ROUTE = "app.get('/sessions/:userId/storage_state'";
const LOCAL_STORAGE_ROUTE = "app.post('/sessions/:userId/local-storage'";

describe('core storage_state export with persistence', () => {
  const withIndexedDB = {
    cookies: [],
    origins: [{ origin: 'https://fixture.invalid', localStorage: [], indexedDB: [{ name: 'login-fixture', version: 1, stores: [] }] }],
  };
  const withoutIndexedDB = { cookies: [], origins: [{ origin: 'https://fixture.invalid', localStorage: [] }] };
  let profileDir;

  beforeEach(async () => {
    profileDir = await fs.mkdtemp(path.join(os.tmpdir(), 'cfx-core-storage-'));
  });
  afterEach(async () => {
    await fs.rm(profileDir, { recursive: true, force: true });
  });

  async function exportThroughCoreRoute(pluginConfig) {
    const events = makeEvents();
    const pluginCtx = {
      events, config: { profileDir }, log: () => {}, auth: () => () => {}, normalizeUserId: String,
    };
    await registerPersistence({ get() {}, post() {}, delete() {} }, pluginCtx, pluginConfig);
    const calls = [];
    const session = {
      context: {
        storageState: async (options) => {
          calls.push(options);
          return structuredClone(options?.indexedDB ? withIndexedDB : withoutIndexedDB);
        },
      },
    };
    const routes = loadRoutes({
      sessions: new Map([['fixture', session]]),
      pluginEvents: events,
      pluginCtx,
      createStorageStateExportHandler,
    }, STORAGE_ROUTE, '\n/**');
    const res = response();
    await routes.get('GET /sessions/:userId/storage_state')({ params: { userId: 'fixture' } }, res);
    const saved = JSON.parse(await fs.readFile(getUserPersistencePaths(profileDir, 'fixture').storageStatePath, 'utf8'));
    return { res, calls, saved };
  }

  test('indexedDB opt-in reaches the export and the persisted checkpoint', async () => {
    const { res, calls, saved } = await exportThroughCoreRoute({ indexedDB: true });
    expect(res.statusCode).toBe(200);
    expect(calls).toEqual([{ indexedDB: true }]);
    expect(res.body.origins[0].indexedDB).toHaveLength(1);
    expect(saved.origins[0].indexedDB).toHaveLength(1);
  });

  test('default persistence config keeps the plain export', async () => {
    const { res, calls, saved } = await exportThroughCoreRoute({});
    expect(res.statusCode).toBe(200);
    expect(calls).toEqual([undefined]);
    expect(res.body.origins[0].indexedDB).toBeUndefined();
    expect(saved.origins[0].indexedDB).toBeUndefined();
  });
});

describe('core local-storage import page leases', () => {
  function loadImport(session, closed) {
    return loadRoutes({
      getSession: async () => session,
      acquirePageLease,
      setLeasedPage,
      releasePageLease,
      safePageClose: async (page) => { if (page) closed.push(page); },
      failuresTotal: { labels: () => ({ inc() {} }) },
      classifyError: () => 'unknown',
      safeError: () => 'error',
    }, LOCAL_STORAGE_ROUTE, '\nlet browser =').get('POST /sessions/:userId/local-storage');
  }
  const body = { origins: [{ origin: 'https://fixture.invalid', localStorage: [{ name: 'k', value: 'v' }] }] };

  test('newPage rejection returns 500 and releases the lease', async () => {
    const session = { context: { newPage: async () => { throw new Error('synthetic newPage rejection'); } } };
    const closed = [];
    const res = response();
    await loadImport(session, closed)({ params: { userId: 'fixture' }, body }, res);
    expect(res.statusCode).toBe(500);
    expect(hasActivePageLeases(session)).toBe(false);
    expect(closed).toEqual([]);
  });

  test('successful import closes the page and releases the lease', async () => {
    const page = {
      goto: async () => {},
      url: () => 'https://fixture.invalid/',
      evaluate: async () => true,
    };
    const session = { context: { newPage: async () => page } };
    const closed = [];
    const res = response();
    await loadImport(session, closed)({ params: { userId: 'fixture' }, body }, res);
    expect(res.statusCode).toBe(200);
    expect(res.body).toEqual({ ok: true, userId: 'fixture', origins: 1, entries: 1 });
    expect(hasActivePageLeases(session)).toBe(false);
    expect(closed).toEqual([page]);
  });
});
