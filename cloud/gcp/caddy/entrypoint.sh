#!/bin/sh
# Build a Caddyfile from plaintext passwords so bcrypt $ signs never reach git.
set -eu

: "${METRICS_DOMAIN:?}"
: "${ACME_EMAIL:?}"
: "${PROM_INGEST_USER:?}"
: "${PROM_INGEST_PASSWORD:?}"
: "${PROM_VIEWER_USER:?}"
: "${PROM_VIEWER_PASSWORD:?}"

escape() {
  printf '%s' "$1" | sed 's/\$/$$/g'
}

INGEST_HASH=$(escape "$(caddy hash-password --plaintext "$PROM_INGEST_PASSWORD")")
VIEWER_HASH=$(escape "$(caddy hash-password --plaintext "$PROM_VIEWER_PASSWORD")")

cat > /tmp/Caddyfile <<EOF
{
  email ${ACME_EMAIL}
}

${METRICS_DOMAIN} {
  encode gzip

  handle /api/v1/write* {
    rate_limit {
      zone remote_write {
        key {remote_host}
        events 300
        window 1m
      }
      disable_metrics
    }
    basic_auth {
      ${PROM_INGEST_USER} ${INGEST_HASH}
    }
    reverse_proxy prometheus:9090
  }

  handle /alertmanager/* {
    basic_auth {
      ${PROM_VIEWER_USER} ${VIEWER_HASH}
    }
    reverse_proxy alertmanager:9093
  }

  handle {
    basic_auth {
      ${PROM_VIEWER_USER} ${VIEWER_HASH}
    }
    reverse_proxy prometheus:9090
  }
}
EOF

if [ "${1:-run}" = "validate" ]; then
  exec caddy validate --config /tmp/Caddyfile --adapter caddyfile
fi

exec caddy run --config /tmp/Caddyfile --adapter caddyfile
