#!/bin/sh
# Replace the contents of one Docker volume from a tar made by backup-volume.sh.
# Stop the container first. A restore into a running TSDB corrupts it.
set -eu

VOLUME=${1:?volume name}
ARCHIVE=${2:?path to the .tar.gz}

if [ ! -f "$ARCHIVE" ]; then
  echo "archive not found: ${ARCHIVE}" >&2
  exit 1
fi
if [ -n "$(docker ps -q --filter "volume=${VOLUME}")" ]; then
  echo "stop the container that mounts ${VOLUME} before restoring it" >&2
  docker ps --filter "volume=${VOLUME}" >&2
  exit 1
fi

case "$ARCHIVE" in
  /*) ARCHIVE_DIR=$(dirname "$ARCHIVE") ;;
  *) ARCHIVE_DIR="$(pwd)/$(dirname "$ARCHIVE")" ;;
esac
ARCHIVE_NAME=$(basename "$ARCHIVE")

docker volume create "$VOLUME" >/dev/null
docker run --rm \
  -v "${VOLUME}:/volume" \
  -v "${ARCHIVE_DIR}:/backup:ro" \
  alpine:3.21@sha256:bc21487101ae47172509130ee1092cc273a831968d64b617776d1f69c81e42ab \
  sh -c 'find /volume -mindepth 1 -delete && tar xzf "/backup/'"${ARCHIVE_NAME}"'" -C /volume'
echo "restored ${VOLUME} from ${ARCHIVE_NAME}"
