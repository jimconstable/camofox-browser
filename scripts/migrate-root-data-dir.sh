#!/bin/sh
# Copy a pre-v1.19 (root-run) camofox data directory into a NEW directory that
# the non-root v1.19 image can use, without touching the original.
#
# Before v1.19 the image ran as root and kept its writable state in
# /root/.camofox (cookies/, uploads/, profiles/, traces/), so a bind-mounted
# host directory ends up root-owned. The v1.19 image runs as uid 1000, gid 0 and
# reads $HOME/.camofox = /home/camofox/.camofox. This script makes a verified
# copy owned by 1000:0 with group = user permissions and no "other" access.
#
# Run it as root INSIDE the new image, with the old directory mounted
# READ-ONLY and an EMPTY destination directory mounted read-write:
#
#   docker run --rm --user 0:0 --network none \
#     -v /old/data:/migrate/src:ro -v /new/data:/migrate/dst \
#     --entrypoint sh IMAGE scripts/migrate-root-data-dir.sh /migrate/src /migrate/dst
#
# Exit codes (nothing is written to DST unless the copy starts):
#   0 copied and verified
#   2 usage error
#   3 source missing, not a directory, or unreadable
#   4 destination missing, not a directory, or not empty
#   5 not running as root (ownership cannot be set)
#   6 copy or verification failed; DST is emptied again, SRC untouched
#
# File contents are never printed; on a verification mismatch only relative
# paths are reported.

set -eu

TARGET_UID="${CAMOFOX_TARGET_UID:-1000}"
TARGET_GID="${CAMOFOX_TARGET_GID:-0}"

fail() { code="$1"; shift; echo "migrate: ERROR: $*" >&2; exit "$code"; }

[ "$#" -eq 2 ] || fail 2 "usage: $0 SRC_DIR DST_DIR"
SRC="$1"
DST="$2"

[ -d "$SRC" ] || fail 3 "source '$SRC' does not exist or is not a directory"
[ -r "$SRC" ] && [ -x "$SRC" ] || fail 3 "source '$SRC' is not readable"
# Every entry under SRC must be readable before anything is copied.
unreadable="$(find "$SRC" ! -readable -print 2>&1 | head -5 || true)"
[ -z "$unreadable" ] || fail 3 "unreadable entries under source (first 5): $unreadable"
[ -d "$DST" ] || fail 4 "destination '$DST' does not exist or is not a directory"
[ -z "$(ls -A "$DST")" ] || fail 4 "destination '$DST' is not empty; refusing to overwrite"
[ "$(id -u)" -eq 0 ] || fail 5 "must run as root (--user 0:0) to set ownership on the copy"

cleanup_dst() {
  # Only ever removes the contents of DST, which was verified empty above.
  find "$DST" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
}

manifest() {
  # Relative path + sha256 for every regular file, sorted.
  (cd "$1" && find . -type f -exec sha256sum {} + | LC_ALL=C sort -k2)
}

# From here on any failure (copy, chown, hashing) empties DST and exits 6.
COMPLETE=0
on_exit() {
  rc=$?
  if [ "$COMPLETE" -ne 1 ]; then
    cleanup_dst
    [ "$rc" -eq 6 ] || echo "migrate: ERROR: failed (status $rc); destination emptied, source untouched" >&2
    exit 6
  fi
}
trap on_exit EXIT

cp -a "$SRC"/. "$DST"/ || fail 6 "copy failed; destination emptied, source untouched"

# The directories the runtime expects (lib/config.js) exist in the copy.
for d in cookies uploads profiles traces; do
  mkdir -p "$DST/$d"
done

chown -R "$TARGET_UID:$TARGET_GID" "$DST"
chmod -R u+rwX,g=u,o-rwx "$DST"

src_manifest="$(manifest "$SRC")"
dst_manifest="$(manifest "$DST")"
if [ "$src_manifest" != "$dst_manifest" ]; then
  echo "migrate: mismatched files:" >&2
  printf '%s\n' "$src_manifest" > /tmp/migrate.src
  printf '%s\n' "$dst_manifest" > /tmp/migrate.dst
  diff /tmp/migrate.src /tmp/migrate.dst | sed -n 's/^[<>] [0-9a-f]*  /  /p' | sort -u >&2 || true
  rm -f /tmp/migrate.src /tmp/migrate.dst
  fail 6 "verification failed; destination emptied, source untouched"
fi

files="$(printf '%s\n' "$src_manifest" | grep -c . || true)"
bytes="$(du -sb "$DST" | cut -f1)"
COMPLETE=1
echo "migrate: OK: $files files verified, $bytes bytes, owner $TARGET_UID:$TARGET_GID, mode g=u,o-rwx"
echo "migrate: source left unchanged: $SRC"
