#!/bin/sh
# Build the Caddy image that includes the rate-limit module.
# Optional: PLATFORM=linux/amd64 for the GCP VM, PLATFORM=linux/arm64 for a t4g.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)

if [ -n "${PLATFORM:-}" ]; then
  docker buildx build --platform "$PLATFORM" --load \
    -t edgesight-caddy:2.10 \
    "$ROOT/cloud/caddy"
else
  docker build -t edgesight-caddy:2.10 "$ROOT/cloud/caddy"
fi
