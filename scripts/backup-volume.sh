#!/bin/sh
# Archive one Docker volume. Refuses to run while a container has it mounted,
# so the tar is not taken from a live Prometheus or Loki.
set -eu

VOLUME=${1:?volume name, for example edgesight-metrics_prometheus-data}
DEST=${2:-$HOME/edgesight-backups}

if [ -n "$(docker ps -q --filter "volume=${VOLUME}")" ]; then
  echo "stop the container that mounts ${VOLUME} before backing it up" >&2
  docker ps --filter "volume=${VOLUME}" >&2
  exit 1
fi

mkdir -p "$DEST"
case "$DEST" in
  /*) ;;
  *) DEST="$(pwd)/$DEST" ;;
esac

STAMP=$(date -u +%Y%m%dT%H%M%SZ)
NAME="${VOLUME}-${STAMP}.tar.gz"
docker run --rm \
  -v "${VOLUME}:/volume:ro" \
  -v "${DEST}:/backup" \
  alpine:3.21@sha256:bc21487101ae47172509130ee1092cc273a831968d64b617776d1f69c81e42ab \
  tar czf "/backup/${NAME}" -C /volume .
echo "${DEST}/${NAME}"
