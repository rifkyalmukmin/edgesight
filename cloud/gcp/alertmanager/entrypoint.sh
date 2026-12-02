#!/bin/sh
# Render Alertmanager config from the environment, then start or validate it.
set -eu

OUT=/tmp/alertmanager.yml
{
  cat <<'EOF'
route:
  receiver: pages
  group_by: ["alertname", "site", "slo"]
  group_wait: 10s
  group_interval: 5m
  repeat_interval: 3h
  routes:
    - matchers:
        - severity="none"
      receiver: heartbeat
      group_wait: 0s
      repeat_interval: 1h
    - matchers:
        - demo="true"
      receiver: demo
      group_wait: 10s
      repeat_interval: 1h
receivers:
  - name: pages
EOF
  if [ -n "${DISCORD_WEBHOOK_URL:-}" ]; then
    cat <<EOF
    discord_configs:
      - webhook_url: "${DISCORD_WEBHOOK_URL}"
        send_resolved: true
EOF
  fi
  printf '  - name: demo\n'
  printf '  - name: heartbeat\n'
  if [ -n "${HEALTHCHECKS_URL:-}" ]; then
    cat <<EOF
    webhook_configs:
      - url: "${HEALTHCHECKS_URL}"
        send_resolved: false
EOF
  fi
} > "$OUT"

if [ "${1:-run}" = "validate" ]; then
  exec /bin/amtool check-config "$OUT"
fi

: "${EXTERNAL_URL:?}"
EXTERNAL_URL=${EXTERNAL_URL%/}

exec /bin/alertmanager \
  --config.file="$OUT" \
  --storage.path=/alertmanager \
  --web.route-prefix=/alertmanager \
  --web.external-url="${EXTERNAL_URL}/alertmanager"
