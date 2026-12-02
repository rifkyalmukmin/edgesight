#!/bin/sh
# Prove backup-volume.sh and restore-volume.sh round-trip a marker file.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
VOL="edgesight-backup-test-$$"
DEST="${TMPDIR:-/tmp}/edgesight-backup-$$"

cleanup() {
  docker rm -f "${VOL}-hold" >/dev/null 2>&1 || true
  docker volume rm "$VOL" >/dev/null 2>&1 || true
  rm -rf "$DEST"
}
trap cleanup EXIT

docker volume create "$VOL" >/dev/null
docker run --rm -v "${VOL}:/volume" alpine:3.21@sha256:bc21487101ae47172509130ee1092cc273a831968d64b617776d1f69c81e42ab sh -c 'printf marker > /volume/marker.txt'
docker run -d --name "${VOL}-hold" -v "${VOL}:/volume" alpine:3.21@sha256:bc21487101ae47172509130ee1092cc273a831968d64b617776d1f69c81e42ab sleep 60 >/dev/null
if sh "$ROOT/scripts/backup-volume.sh" "$VOL" "$DEST" >/dev/null 2>&1; then
  docker rm -f "${VOL}-hold" >/dev/null 2>&1 || true
  echo "backup ran while a container had the volume mounted" >&2
  exit 1
fi
docker rm -f "${VOL}-hold" >/dev/null
ARCHIVE=$(sh "$ROOT/scripts/backup-volume.sh" "$VOL" "$DEST")
docker run --rm -v "${VOL}:/volume" alpine:3.21@sha256:bc21487101ae47172509130ee1092cc273a831968d64b617776d1f69c81e42ab sh -c 'rm -f /volume/marker.txt; printf gone > /volume/other.txt'
sh "$ROOT/scripts/restore-volume.sh" "$VOL" "$ARCHIVE"
got=$(docker run --rm -v "${VOL}:/volume" alpine:3.21@sha256:bc21487101ae47172509130ee1092cc273a831968d64b617776d1f69c81e42ab cat /volume/marker.txt)
test "$got" = "marker"
if docker run --rm -v "${VOL}:/volume" alpine:3.21@sha256:bc21487101ae47172509130ee1092cc273a831968d64b617776d1f69c81e42ab sh -c 'test -f /volume/other.txt'; then
  echo "restore left a file that was not in the archive" >&2
  exit 1
fi
echo "backup restore ok"
