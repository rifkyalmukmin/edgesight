#!/bin/sh
# TLS and basic auth for the public log push. Grafana has its own login.
set -eu

: "${OBSERVE_DOMAIN:?}"
: "${ACME_EMAIL:?}"
: "${LOKI_INGEST_USER:?}"
: "${LOKI_INGEST_PASSWORD:?}"

escape() {
  printf '%s' "$1" | sed 's/\$/$$/g'
}

INGEST_HASH=$(escape "$(caddy hash-password --plaintext "$LOKI_INGEST_PASSWORD")")

cat > /tmp/Caddyfile <<EOF
{
  email ${ACME_EMAIL}
}

${OBSERVE_DOMAIN} {
  encode gzip

  handle /loki/api/v1/push {
    rate_limit {
      zone loki_push {
        key {remote_host}
        events 300
        window 1m
      }
      disable_metrics
    }
    basic_auth {
      ${LOKI_INGEST_USER} ${INGEST_HASH}
    }
    reverse_proxy loki:3100
  }

  handle {
    reverse_proxy grafana:3000
  }
}
EOF

if [ "${1:-run}" = "validate" ]; then
  exec caddy validate --config /tmp/Caddyfile --adapter caddyfile
fi

exec caddy run --config /tmp/Caddyfile --adapter caddyfile
