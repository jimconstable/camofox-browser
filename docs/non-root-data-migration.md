# Non-root data migration (v1.18.x → v1.19.0)

From v1.19.0 both `Dockerfile` and the published `Dockerfile.ci` image run as
**uid 1000 (`camofox`), gid 0**, with `HOME=/home/camofox`. Writable state
(`cookies/`, `uploads/`, `profiles/`, `traces/`) therefore lives in
**`/home/camofox/.camofox`**, not `/root/.camofox`. The Camoufox binary is baked
at `/opt/camoufox-cache/camoufox` and is not part of the data volume.

A data directory written by a v1.18.x (root) container is root-owned, so it
cannot simply be re-mounted:

| Mistake | What happens (tested) |
| --- | --- |
| Keep `-v DATA:/root/.camofox` | uid 1000 cannot reach `/root`. The server starts healthy, but every user is **silently logged out**. New state is written to the container layer and lost when the container is recreated. `DATA` is not modified. |
| Mount the root-owned `DATA` at `/home/camofox/.camofox` | Root-owned `0600` profiles fail with `EACCES` on load (`failed to load persisted storage state`) and on every checkpoint (`failed to persist storage state`). Sessions start logged out, and the files are not modified. (Untested inference: root-owned `0644` files under `0755` directories would load, but checkpoints would still fail.) |

Migrate into a **new** directory with `scripts/migrate-root-data-dir.sh`, which ships
in the image. It runs as root in a throwaway container with no network. The old
directory is mounted **read-only**, so it stays intact as the rollback copy. The
script:

- refuses a missing or unreadable source (exit 3), a non-empty destination (exit 4), or a non-root
  caller (exit 5) without writing anything;
- copies with `cp -a`, creates `cookies/ uploads/ profiles/ traces/`, then sets `1000:0` ownership
  and `u+rwX,g=u,o-rwx` permissions on the **copy only**;
- compares a sha256 manifest of source and copy, and empties the destination on any failure
  (exit 6);
- never prints file contents.

On the host, uid 1000 is normally the deploying user. The migrated copy is therefore owned
by that user, with no world access and no `chmod 777`. The original root-owned directory is
never `chown`ed.

## Operator cutover procedure

> Not executed as part of the v1.19.0 integration PR. It needs a separately approved
> maintenance window, the merged and published image digest, and the operator's own backup.
> Values below are this deployment's current ones; confirm them with `docker inspect` first.

```sh
OLD_CONTAINER=camofox-browser
OLD_DIR=/home/jim/.camofox-docker            # currently bound to /root/.camofox
NEW_DIR=/home/jim/.camofox-docker-v1.19      # must not exist yet
BACKUP_DIR=/home/jim/backups/camofox         # outside any build context
NEW_IMAGE=ghcr.io/jimconstable/camofox-browser@sha256:<published v1.19.0 digest>
```

1. **Record the current deployment** to recreate it exactly. Record the image digest,
   environment variable names, port bindings (currently `192.168.43.53` ports 9377, 6080
   and 5901→5900), restart policy and binds:
   `docker inspect "$OLD_CONTAINER" > "$BACKUP_DIR/camofox-1.18.1-inspect.json"` (file mode 600; it contains env values).
2. **Pull** `docker pull "$NEW_IMAGE"`.
3. **Drain.** Stop agent traffic. v1.18.x ignores SIGTERM (its `sh -c` CMD does not forward it),
   so a stop does **not** checkpoint live sessions. Persist each active user first with
   `DELETE /sessions/<userId>`, which checkpoints then closes the context. Do **not** call
   `DELETE /sessions/<userId>/storage_state`; that erases saved state.
4. **Stop the old container. Do not remove it.**
   `docker stop -t 30 "$OLD_CONTAINER" && docker rename "$OLD_CONTAINER" "${OLD_CONTAINER}-1.18.1"`
5. **Back up** the old directory. It is root-owned, so archive it from a throwaway container:
   ```sh
   mkdir -p "$BACKUP_DIR" && chmod 700 "$BACKUP_DIR"
   docker run --rm --network none --user 0:0 -v "$OLD_DIR:/src:ro" -v "$BACKUP_DIR:/backup" \
     --entrypoint tar "$NEW_IMAGE" -C /src -czf /backup/camofox-data-1.18.1.tgz .
   docker run --rm --network none --user 0:0 -v "$BACKUP_DIR:/backup:ro" \
     --entrypoint tar "$NEW_IMAGE" -tzf /backup/camofox-data-1.18.1.tgz | wc -l
   ```
6. **Migrate** into the new, empty directory:
   ```sh
   mkdir "$NEW_DIR"
   docker run --rm --network none --user 0:0 \
     -v "$OLD_DIR:/migrate/src:ro" -v "$NEW_DIR:/migrate/dst" \
     --entrypoint sh "$NEW_IMAGE" scripts/migrate-root-data-dir.sh /migrate/src /migrate/dst
   ```
   Expect `migrate: OK: N files verified ...`. Any other exit leaves `NEW_DIR` empty. Fix the
   cause and rerun.
7. **Start v1.19.0** with the recorded settings, the **new** bind target and a stop timeout
   that covers the 45 s graceful-shutdown budget (`CAMOFOX_SHUTDOWN_TIMEOUT_MS`):
   ```sh
   docker run -d --name "$OLD_CONTAINER" --restart unless-stopped --stop-timeout 60 \
     -p 192.168.43.53:9377:9377 -p 192.168.43.53:6080:6080 -p 192.168.43.53:5901:5900 \
     --env-file <recorded env file> \
     -v "$NEW_DIR:/home/camofox/.camofox" "$NEW_IMAGE"
   ```
   Keep the existing network exposure and auth variables (`CAMOFOX_API_KEY`, `VNC_*`, ...)
   unchanged.
8. **Verify:**
   - `docker exec "$OLD_CONTAINER" id` shows `uid=1000(camofox) gid=0(root)`.
   - `/health` reports ok.
   - A known logged-in profile opens still logged in. Check through noVNC or a snapshot of a
     page that shows the login.
   - `docker logs "$OLD_CONTAINER" 2>&1 | grep -c EACCES` is `0`.
   - A test stop is graceful: `docker stop` exits `0` with `storage state persisted ... reason: shutdown` in the logs.

## Rollback

`OLD_DIR` is untouched (mounted read-only during migration) and the 1.18.1 container still exists:

```sh
docker stop -t 60 "$OLD_CONTAINER" && docker rename "$OLD_CONTAINER" "${OLD_CONTAINER}-1.19.0-failed"
docker rename "${OLD_CONTAINER}-1.18.1" "$OLD_CONTAINER" && docker start "$OLD_CONTAINER"
```

Logins and cookies changed **after** cutover exist only in `NEW_DIR` and are not carried back.
If `OLD_DIR` itself is damaged, restore it from `camofox-data-1.18.1.tgz` into a fresh
directory and bind that instead.

## Cleanup (later, separately approved)

After an acceptance period, remove the `-1.18.1` / `-failed` containers. Retain or delete
the backup archive per policy. `OLD_DIR` is root-owned, so removing it needs root. Removal
is deliberately not scripted here.
