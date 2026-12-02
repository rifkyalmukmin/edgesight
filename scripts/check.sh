#!/bin/sh
# Local checks that do not need a cloud account.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
cd "$ROOT"

python3 -m py_compile edge/checkout/server.py
python3 -m json.tool cloud/aws/grafana/dashboards/edgesight.json >/dev/null
sh "$ROOT/scripts/test-checkout.sh"

if ! command -v docker >/dev/null 2>&1; then
  echo "docker is not available; skipped image checks"
  exit 0
fi

echo "checking compose files"
restore_env() {
  if [ "${EDGE_ENV_CREATED:-}" = "1" ]; then rm -f edge/.env; fi
  if [ "${GCP_ENV_CREATED:-}" = "1" ]; then rm -f cloud/gcp/.env; fi
  if [ "${AWS_ENV_CREATED:-}" = "1" ]; then rm -f cloud/aws/.env; fi
}
trap restore_env EXIT
if [ ! -f edge/.env ]; then cp edge/.env.example edge/.env; EDGE_ENV_CREATED=1; fi
if [ ! -f cloud/gcp/.env ]; then cp cloud/gcp/.env.example cloud/gcp/.env; GCP_ENV_CREATED=1; fi
if [ ! -f cloud/aws/.env ]; then cp cloud/aws/.env.example cloud/aws/.env; AWS_ENV_CREATED=1; fi
docker compose -f edge/docker-compose.yml --env-file edge/.env.example config >/dev/null
docker compose -f edge/docker-compose.yml -f edge/docker-compose.lab.yml --env-file edge/.env.example config >/dev/null
docker compose -f cloud/gcp/docker-compose.yml --env-file cloud/gcp/.env.example config >/dev/null
docker compose -f cloud/aws/docker-compose.yml --env-file cloud/aws/.env.example config >/dev/null

echo "checking prometheus config"
docker run --rm --entrypoint promtool \
  -v "$ROOT/cloud/gcp/prometheus/prometheus.yml:/etc/prometheus/prometheus.yml:ro" \
  -v "$ROOT/cloud/gcp/prometheus/rules:/etc/prometheus/rules:ro" \
  prom/prometheus:v3.16.0@sha256:e04987641b57704f408e31f6373ba4138ecf27cb4a165d24aabb6c38fddd0f06 \
  check config /etc/prometheus/prometheus.yml

echo "checking loki config"
docker run --rm \
  -v "$ROOT/cloud/aws/loki/loki.yml:/etc/loki/loki.yml:ro" \
  grafana/loki:3.7.10@sha256:b43c257ccfc925d4a50b8717cac61a3b51df8c48d01847936057e5c4075a24a7 \
  -config.file=/etc/loki/loki.yml -verify-config

echo "checking prometheus rules"
docker run --rm --entrypoint promtool \
  -v "$ROOT/cloud/gcp/prometheus/rules:/rules" \
  prom/prometheus:v3.16.0@sha256:e04987641b57704f408e31f6373ba4138ecf27cb4a165d24aabb6c38fddd0f06 \
  check rules /rules/slo.yml
docker run --rm --entrypoint promtool \
  -v "$ROOT/cloud/gcp/prometheus/rules:/rules" \
  -v "$ROOT/cloud/gcp/prometheus/tests:/tests" \
  prom/prometheus:v3.16.0@sha256:e04987641b57704f408e31f6373ba4138ecf27cb4a165d24aabb6c38fddd0f06 \
  test rules /tests/slo_test.yml

echo "checking alloy config"
docker run --rm \
  -v "$ROOT/edge/alloy:/work" \
  -w /work \
  grafana/alloy:v1.22.0@sha256:9acc2529bc1edb7f5b2bd801dd8334ebc80c158e3a9e5526ecd7c9a273d43189 \
  fmt config.alloy >/tmp/edgesight-alloy.fmt
# fmt prints the file. A second run confirms the formatter accepts it.
docker run --rm \
  -e PROM_REMOTE_WRITE_URL=https://example.duckdns.org/api/v1/write \
  -e PROM_INGEST_USER=ingest \
  -e PROM_INGEST_PASSWORD=secret \
  -e LOKI_PUSH_URL=https://example.duckdns.org/loki/api/v1/push \
  -e LOKI_INGEST_USER=ingest \
  -e LOKI_INGEST_PASSWORD=secret \
  -e SITE=edge-store-01 \
  -e ENV=lab \
  -v "$ROOT/edge/alloy:/etc/alloy:ro" \
  grafana/alloy:v1.22.0@sha256:9acc2529bc1edb7f5b2bd801dd8334ebc80c158e3a9e5526ecd7c9a273d43189 \
  validate /etc/alloy/config.alloy

echo "checking caddy and alertmanager config render"
if ! docker image inspect edgesight-caddy:2.10 >/dev/null 2>&1; then
  sh "$ROOT/scripts/build-caddy.sh"
fi
docker run --rm \
  -e METRICS_DOMAIN=example-metrics.duckdns.org \
  -e ACME_EMAIL=sre@example.com \
  -e PROM_INGEST_USER=ingest \
  -e PROM_INGEST_PASSWORD=secret-ingest \
  -e PROM_VIEWER_USER=viewer \
  -e PROM_VIEWER_PASSWORD=secret-viewer \
  -v "$ROOT/cloud/gcp/caddy/entrypoint.sh:/entrypoint.sh:ro" \
  --entrypoint /bin/sh \
  edgesight-caddy:2.10 \
  /entrypoint.sh validate

docker run --rm \
  -e OBSERVE_DOMAIN=example-observe.duckdns.org \
  -e ACME_EMAIL=sre@example.com \
  -e LOKI_INGEST_USER=ingest \
  -e LOKI_INGEST_PASSWORD=secret-loki \
  -v "$ROOT/cloud/aws/caddy/entrypoint.sh:/entrypoint.sh:ro" \
  --entrypoint /bin/sh \
  edgesight-caddy:2.10 \
  /entrypoint.sh validate

docker run --rm \
  -e DISCORD_WEBHOOK_URL=https://discord.com/api/webhooks/123/abc \
  -e HEALTHCHECKS_URL=https://hc-ping.com/example \
  -e EXTERNAL_URL=https://example-metrics.duckdns.org \
  -v "$ROOT/cloud/gcp/alertmanager/entrypoint.sh:/entrypoint.sh:ro" \
  --entrypoint /bin/sh \
  prom/alertmanager:v0.28.1@sha256:27c475db5fb156cab31d5c18a4251ac7ed567746a2483ff264516437a39b15ba \
  /entrypoint.sh validate

echo "checking volume backup and restore"
sh "$ROOT/scripts/test-backup-restore.sh"

echo "checks passed"
