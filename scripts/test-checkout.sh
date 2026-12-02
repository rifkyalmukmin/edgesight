#!/bin/sh
# Exercise the checkout service without Docker.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
PORT=${PORT:-18080}
TOKEN=${EDGE_TOKEN:-edgesight-test-token}
PID=""

cleanup() {
  if [ -n "$PID" ]; then
    kill "$PID" 2>/dev/null || true
    wait "$PID" 2>/dev/null || true
  fi
}
trap cleanup EXIT

python3 "$ROOT/edge/checkout/test_server.py"

EDGE_TOKEN="$TOKEN" PORT="$PORT" LOADGEN_INTERVAL=30 \
  python3 "$ROOT/edge/checkout/server.py" >/tmp/edgesight-checkout.log 2>&1 &
PID=$!

ready=0
i=0
while [ "$i" -lt 50 ]; do
  if curl -sf "http://127.0.0.1:${PORT}/health" >/dev/null; then
    ready=1
    break
  fi
  i=$((i + 1))
  sleep 0.1
done
if [ "$ready" -ne 1 ]; then
  echo "checkout did not become ready" >&2
  cat /tmp/edgesight-checkout.log >&2
  exit 1
fi

curl -sf -D /tmp/edgesight-headers -o /tmp/edgesight-body \
  -X POST "http://127.0.0.1:${PORT}/checkout" \
  -H 'Content-Type: application/json' \
  --data '{}'
grep -q 'X-Trace-Id' /tmp/edgesight-headers
grep -q '"status":"ok"' /tmp/edgesight-body

metrics=$(curl -sf "http://127.0.0.1:${PORT}/metrics")
printf '%s\n' "$metrics" | grep -q 'http_server_requests_total{route="/checkout",method="POST",status_class="2xx"}'
printf '%s\n' "$metrics" | grep -q 'le="0.4"'
printf '%s\n' "$metrics" | grep -q 'le="+Inf"'
printf '%s\n' "$metrics" | grep -q 'checkout_fault_mode{mode="off"} 1'
printf '%s\n' "$metrics" | grep -q 'checkout_process_start_timestamp_seconds'

curl -sf -X POST "http://127.0.0.1:${PORT}/admin/fault" \
  -H "X-Edge-Token: ${TOKEN}" \
  -H 'Content-Type: application/json' \
  --data '{"mode":"errors"}' >/dev/null

code=$(curl -s -o /tmp/edgesight-fail -w '%{http_code}' -X POST "http://127.0.0.1:${PORT}/checkout" --data '{}')
test "$code" = "500"
grep -q '"trace_id"' /tmp/edgesight-fail

unauth=$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:${PORT}/admin/fault" --data '{"mode":"off"}')
test "$unauth" = "401"

wrong=$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:${PORT}/admin/fault" \
  -H 'X-Edge-Token: not-the-token' --data '{"mode":"off"}')
test "$wrong" = "401"

over=$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:${PORT}/checkout" \
  --data "$(python3 -c 'print("x"*5000)')")
test "$over" = "413"

echo "checkout service ok"
