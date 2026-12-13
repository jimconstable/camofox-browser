# Upstream v1.19.0 reconciliation

Audit record for merging `jo-inc/camofox-browser` tag **v1.19.0** into this fork. The merge
is a true `--no-ff` merge commit and every conflict was resolved by intent. Follow-up
commits sit on top of it. Earlier records: `docs/upstream-v1.14.0-reconciliation.md`,
`docs/upstream-v1.17.0-reconciliation.md`, `docs/upstream-v1.18.1-reconciliation.md`.
The data-volume cutover runbook is in `docs/non-root-data-migration.md`.

## Sources

| Role | SHA | Description |
| --- | --- | --- |
| First parent (`ours`) | `fedc921413a4300b65327752dffc3ec145b1cf94` | fork `master` (PR #10 merge, v1.18.1). The deployed revision. |
| Second parent (`theirs`) | `31376c27db94204ffdc635ae71a7f61328e91a5e` | annotated tag `v1.19.0` (tag object `4289ff52`): "Merge release/1.19 into master (v1.19.0)" |
| Merge base | `39c82094013480b373df6600d44c7f036f58356e` | upstream v1.18.1 |
| Merge commit | `b71bdf7` | "chore: reconcile upstream v1.19.0" |
| Branch | `chore/reconcile-upstream-v1.19.0` | |

The exact release tag is merged, not `upstream/master`. Upstream contributed 75 commits
across 88 files. The fork carried 25 commits (including merges) relative to the merge base.

## What upstream v1.19.0 brings (adopted as-is)

- **Non-root Docker runtime** (`Dockerfile`, 3619c69). The image runs as uid 1000 with gid 0
  and `HOME=/home/camofox`. Camoufox is baked at `/opt/camoufox-cache/camoufox`, with both
  `XDG_CACHE_HOME` and `CAMOUFOX_INSTALL_DIR` pinned. The data dir moves to
  `/home/camofox/.camofox`. Upstream changed only `Dockerfile` here; see follow-up 2 for
  `Dockerfile.ci`.
- **Camoufox `152.0.4-beta.30`** in `Dockerfile`, `Dockerfile.ci`, `Makefile` and
  `build.ps1`, which is upstream's npm/CI release. `camoufoxVersionConsistency.test.js` now
  enforces it.
- **Downloads**: `GET /tabs/:tabId/downloads/:downloadId/content`; completed downloads
  persist and failed artifacts are removed.
- **New routes**: `/tabs/:id/{activate,ax,actionables,tables/:tableId/rows,mouse-wheel,drag,init-script}`,
  plus storage-state export and localStorage import. Coordinate clicks,
  `annotateScreenshot`, `CAMOFOX_OS`, and per-request evaluate `timeoutMs`.
- **MCP**: HTTP↔MCP tool parity, gated by `mcpHttpParity.test.js`. Adds `camofox_upload`
  and per-call userId/sessionKey behind `CAMOFOX_MCP_USER_IDS`.
- **Reliability**: reusable health-probe context (`lib/health-probe.js`); retriable
  `503 tab_create_warming` with one bounded extension; cgroup memory-pressure refusal;
  popup self-close isolation; tab recycling scoped by session key; browser startup no longer
  gated on a Google probe; re-entrancy guard on memory-pressure restart; and a
  persistence-safe shutdown budget (`CAMOFOX_SHUTDOWN_TIMEOUT_MS`, default 45 s).
- **VNC**: raises a session's window on the shared display.
- Dependabot override bumps (root and `mcp/`).

## Conflicts and resolutions

| # | File | Resolution |
| --- | --- | --- |
| 1 | `server.js` (imports) | Kept both `readDownloadContent` (upstream) and `sanitizeFilename` (fork). |
| 2 | `server.js` (routes) | Kept **both**: the fork's `POST /tabs/:tabId/download` same-origin authenticated stream and upstream's `GET /tabs/:tabId/downloads/:downloadId/content`. The paths are distinct, and each keeps its own `@openapi` block. |
| 3 | `server.js` (health probe) | Adopted upstream's reusable `healthProbe.probe()` and kept the fork's `const probeBrowser = browser` pin. On failure the probe context is disposed. If the browser was replaced or nulled mid-probe, or recovery is running, the probe logs and returns. Otherwise it counts the failure and restarts. The fork's bootstrap page lease in `getSession()` auto-merged unchanged. |
| 4 | `Dockerfile` | Upstream's non-root block plus the fork's OCI label `ARG`/`LABEL`s. The digest-pinned base, `npm ci --ignore-scripts`, `COPY mcp/`, cookies import guard and pinned yt-dlp were already merged. |
| 5 | `Makefile`, `build.ps1` | Fork versions (pin comments), with `beta.30`. |
| 6 | `.github/workflows/ci.yml` | Fork job layout. Upstream's only change carried over: `browserRestart410.test` leaves the verify job's run and joins the browser-backed unit step. |
| 7 | `package.json` | Upstream's version and overrides, re-applying the fork deltas: exact `playwright-core 1.58.1`, `jest-junit` devDependency in place of the `openclaw` devDependency (type shim retained), and `jest-junit → uuid ^11.1.1`. |
| 8 | `package-lock.json` | Reset to upstream's lock and regenerated with `npm install --package-lock-only --ignore-scripts`. Packages differ from upstream only by `playwright-core 1.62.1 → 1.58.1`, plus `jest-junit`, `mkdirp`, `uuid`, `xml`, and the lock-only nested `openclaw/node_modules/playwright-core`. This matches the v1.17/v1.18.1 delta. |
| 9 | `mcp/package.json`, `mcp/package-lock.json` | Upstream versions. Follow-up 1 then bumps them. |
| 10 | `openapi.json` | Regenerated (`npm run generate-openapi`, 49 paths). It differs from upstream only by the fork's `/tabs/{tabId}/download`. |
| 11 | `tests/unit/launchCompat.test.js` | Upstream version, which matches the health-probe refactor. |

Two test adjustments are required by the merge and are included in the merge commit:
- `sessionLifecycleRaces.test.js`: the probe-pin source assertion now targets `healthProbe.probe()`.
- `mcpHttpParity.test.js`: classifies the fork route `POST /tabs/{tabId}/download` as
  infra/file-streaming, beside the two download routes.

`playwright-core` stays at the fork's exact `1.58.1`. Upstream ships `1.62.1` with
`lib/viewport-transport-shim.js`, which strips `isMobile`/`screenSize` from Juggler
messages. The shim is harmless on 1.58.1, and the full browser suites pass on it (below).

## Follow-up commits

1. `d836778` **fix(deps): clear gated MCP audit.** Pristine v1.19.0 `mcp/` fails CI's gated
   `npm audit --prefix mcp --omit=dev` with 4 advisories: 1 critical (`cross-spawn` 7.0.6,
   Windows-only) and 3 moderate (`hono` chain). Overrides `hono 4.13.26` and
   `cross-spawn 7.1.2` bring it to 0 vulnerabilities. The root `npm audit` stays ungated and
   untouched, as in earlier reconciliations.
2. `b2af545` **build(docker): run the published Dockerfile.ci image as non-root.**
   Upstream left `Dockerfile.ci`, the file this fork's GHCR publisher builds, running as
   root. It now gets the same runtime contract as upstream's `Dockerfile`: Camoufox at
   `/opt/camoufox-cache`, `XDG_CACHE_HOME`/`CAMOUFOX_INSTALL_DIR`, a uid 1000/gid 0 user,
   `HOME=/home/camofox`, group-0 `g=u` and `USER 1000`. Without this, the published image
   would keep the root/`/root/.camofox` layout while `Dockerfile` moved.
3. `d229ac8` **feat(scripts): verified root→non-root data directory migration.**
   `scripts/migrate-root-data-dir.sh` plus refusal-path tests. `publishedImageDockerfile.test.js`
   pins `Dockerfile.ci` to the non-root contract.
4. `5069d04` **fix(docker): `exec node`** in both Dockerfiles' `CMD`. Under `sh -c` the
   shell does not forward SIGTERM. Both the 1.18.1 production image and v1.19.0's CMD took
   the whole stop timeout and exited **137** (SIGKILL), so `gracefulShutdown()` and the
   persistence shutdown checkpoint never ran. With `exec` the stop finishes in about 1 s
   with exit 0, and a live session's state is saved (`reason: shutdown`).
5. This record and `docs/non-root-data-migration.md`.
6. **fix(ci): run `popupSelfClose` in the browser-backed lane.** This test is new in v1.19.0
   and starts a real server through `tests/helpers/startServer.js`. Upstream's verify job
   downloads Camoufox. The fork's verify job does not (`CAMOFOX_SKIP_DOWNLOAD`), so the test
   failed there on the first PR run with a 500 on tab create. It now runs with the other
   seven `startServer` files in `browser-tests`, which keeps the fork's rule that the
   excluded files are exactly those that call `startServer`.

## Review round 1 resolutions

| Finding | Resolution |
| --- | --- |
| P1 `server.js` core `GET /sessions/:userId/storage_state` shadows the VNC handler and drops the persistence plugin's IndexedDB opt-in, so the awaited export event overwrote a complete checkpoint | `d41aff7`: the route passes `getStorageStateOptions: () => pluginCtx.persistenceStorageStateOptions`, read per request. `tests/unit/coreStorageRoutes.test.js` runs the exact route source with the real export handler and persistence plugin: the IndexedDB checkpoint is kept, and the default export is unchanged |
| P2 `server.js` local-storage import awaited `newPage()` before its `try`, so a rejection leaked the active page lease | `d41aff7`: page creation is inside the `try`. The `finally` always closes the page (if any) and releases the lease. Covered for rejection (500, lease released) and success |
| P2 runbook: inspect output (env secrets) written before the backup dir was private; verification did not check the real exit code or restart the replacement | `docs/non-root-data-migration.md`: step 1 creates `$BACKUP_DIR` mode 700 under `umask 077` before writing the inspect file mode 600. Step 8 checks `State.ExitCode`/`OOMKilled` and the `reason: shutdown` checkpoint log after the test stop, then `docker start` and repeats health, logged-in profile and `EACCES` checks before traffic resumes. Not executed |

## Fork behaviour retained

| Area | Status |
| --- | --- |
| `POST /tabs/:tabId/download` same-origin authenticated stream (redirects confined to origin, no `Set-Cookie` relay) | Retained; e2e `downloadsImages` |
| Health-probe browser pin / abort-on-intentional-close | Retained on the new probe; `sessionLifecycleRaces` |
| Bootstrap page lease across `session:created` | Retained; `sessionLifecycleRaces` |
| Persistence plugin + `COPY mcp/` + cookies import guard in both Dockerfiles | Retained; image import closure check |
| VNC socket discovery / `kill -0` recovery, `VNC_RFB_BIND` | Retained (upstream-shared) |
| YouTube plugin, pinned + checksummed yt-dlp | Retained; `deterministicBuildPins` |
| Digest-pinned base image, `npm ci --ignore-scripts`, OCI labels, immutable GHCR publisher, PR-only CI, OpenClaw type shim | Retained |

## Local validation (Node 22.23.0, isolated clone, isolated Camoufox cache)

Camoufox `152.0.4-beta.30` was provisioned with `npm run fetch-bin` into a task-local
`XDG_CACHE_HOME`/`CAMOUFOX_INSTALL_DIR`. The host's own cache was not touched.

- `npm ci`, `npm run build` (no TS errors), OpenAPI regenerated.
- `npm run test:unit`: 98/98 suites, 1140 passed, 2 skipped. This includes the browser-backed
  `security`/`cookies`/`tabRecycling`/`tabLifecycleContract`/`operationalFailures`/`timeoutContinuation`/`browserRestart410`.
- `jest scripts/`: 3/3 suites, 14 passed. `npm run test:plugins`: 7/7 suites, 51 passed.
  `npm run test:mcp` passes. `npm audit --prefix mcp --omit=dev`: 0 vulnerabilities.
- `npm run test:e2e`: 18/18 suites, 90/90. The first run had 1 failure in
  `tabCreateCleanup` (got `409 navigation_race` instead of `503 tab_create_warming`). It ran
  while two `--no-cache` Docker builds loaded the host. The test passed alone, and the full
  rerun on a quiet host passed 90/90.
- Clean builds from `git archive` (no local `node_modules` in the context):
  `docker buildx build --no-cache -f Dockerfile.ci --platform linux/amd64` and
  `docker build --no-cache .` both exit 0.
- In both images:
  - The default user is `uid=1000(camofox) gid=0(root)`.
  - `/opt/camoufox-cache/camoufox/camoufox-bin` is present, `version.json` reports `beta.30`, and `/root` is unreadable.
  - yt-dlp, x11vnc, websockify and Xvfb are present.
  - `import()` succeeds for `lib/{cookies,camoufox-download,downloads,persistence,health-probe}.js`, `mcp/lib/{cookies,tool-contracts}.mjs`, the vnc/persistence/youtube plugins, `playwright-core` (1.58.1) and `camoufox-js`. `openclaw`/`undici` are absent.
  - The MCP SDK is not installed in-image. This matches the 1.18.1 image; the stdio MCP server is not run there.
- **Disposable migration canary**, run with both images. Everything is synthetic: a
  task-owned network, loopback-only ports and a local fixture site. No production container,
  data or ports are involved.
  1. The 1.18.1 production image, running as root in a new container against an empty
     directory, writes `profiles/<hash>/{storage-state,meta}.json` owned `0:0`.
  2. Failure path: the new image with the old directory still at `/root/.camofox` is healthy,
     but the session is not restored. The data is unchanged.
  3. Failure path: the new image with root-owned `0600` profiles at the new path is healthy,
     and `EACCES` is logged on load and checkpoint. The profile bytes are unchanged.
  4. Migration refusals, with nothing written: non-empty destination (exit 4), missing
     source (exit 3), unreadable source as uid 1000 (exit 3), non-root caller (exit 5).
  5. Migration exits 0. The sha256 manifest is verified, the source is unchanged, and every
     entry is `1000:0` with no other-access (dirs 770, files 660).
  6. On the migrated data, as uid 1000 with VNC enabled:
     - `/health` ok and tab create OK.
     - The migrated cookie is restored.
     - Same-origin `/download` returns 200 (38 177 B); cross-origin returns 400.
     - The downloads list returns 200.
     - noVNC `vnc.html` returns 200, and `/websockify` gives the RFB `003.008` handshake.
  7. Restart with a **live** session: the stop exits 0 in about 1 s, logging `shutting down`
     and `storage state persisted (reason: shutdown)`. After start, the new cookie is
     restored and VNC re-attaches. No root-owned files exist, with 0 error lines and 0 plugin
     failures.
  8. Containers, network and fixtures are removed.

## Not done here

Merging, GHCR publication, deployment, production stop/restart, and real profile migration
are all out of scope. Merging to `master` automatically runs `publish-image.yml`, which
publishes `Dockerfile.ci` for amd64 and arm64 with immutable `sha-<commit>` tags. The
cutover is `docs/non-root-data-migration.md`, which needs separate approval. Root `npm audit`
findings and an MCP tool for the fork's download route are also out of scope.
