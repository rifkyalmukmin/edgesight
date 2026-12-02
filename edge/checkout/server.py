#!/usr/bin/env python3
"""Checkout service that runs on the edge site.

The service is the workload under observation. It records a small set of
Prometheus metrics and one JSON log line per request. Fault modes exist so a
demo can burn the availability SLO, the latency SLO, or both, without changing
code.
"""

from __future__ import annotations

import hmac
import json
import os
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SITE = os.environ.get("SITE", "edge-store-01")
TOKEN = os.environ.get("EDGE_TOKEN", "")
PORT = int(os.environ.get("PORT", "8080"))
LOADGEN_INTERVAL = float(os.environ.get("LOADGEN_INTERVAL", "2"))
LOG_PATH = os.environ.get("LOG_PATH", "")
_LOG_MAX_BYTES = 8 * 1024 * 1024
_MAX_BODY = 4096

# Label text is part of the SLO query. Keep these strings stable.
BUCKETS = (
    (0.05, "0.05"),
    (0.1, "0.1"),
    (0.25, "0.25"),
    (0.4, "0.4"),
    (1.0, "1"),
    (2.5, "2.5"),
)

_lock = threading.Lock()
_log_lock = threading.Lock()
_counts: dict[tuple[str, str, str], int] = {}
_hists: dict[tuple[str, str], dict] = {}
_fault_mode = "off"
_STARTED = time.time()


def log(level: str, msg: str, **fields: object) -> None:
    record = {
        "ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "level": level,
        "service": "checkout-edge",
        "site": SITE,
        "msg": msg,
    }
    record.update(fields)
    line = json.dumps(record, separators=(",", ":"))
    print(line, flush=True)
    _append_log_file(line)


def _append_log_file(line: str) -> None:
    if not LOG_PATH:
        return
    with _log_lock:
        try:
            if os.path.exists(LOG_PATH) and os.path.getsize(LOG_PATH) >= _LOG_MAX_BYTES:
                os.replace(LOG_PATH, LOG_PATH + ".1")
            with open(LOG_PATH, "a", encoding="utf-8") as handle:
                handle.write(line + "\n")
        except OSError:
            return


def observe(route: str, method: str, status_class: str, duration: float) -> None:
    with _lock:
        key = (route, method, status_class)
        _counts[key] = _counts.get(key, 0) + 1
        hist = _hists.setdefault(
            (route, method),
            {"sum": 0.0, "count": 0, "buckets": {label: 0 for _, label in BUCKETS}},
        )
        hist["sum"] += duration
        hist["count"] += 1
        for bound, label in BUCKETS:
            if duration <= bound:
                hist["buckets"][label] += 1


def snapshot() -> tuple[dict, dict, str]:
    with _lock:
        counts = dict(_counts)
        hists = {
            key: {
                "sum": value["sum"],
                "count": value["count"],
                "buckets": dict(value["buckets"]),
            }
            for key, value in _hists.items()
        }
        return counts, hists, _fault_mode


def render_metrics() -> str:
    counts, hists, mode = snapshot()
    lines = [
        "# HELP http_server_requests_total Completed HTTP requests.",
        "# TYPE http_server_requests_total counter",
        "# HELP http_server_request_duration_seconds Request duration in seconds.",
        "# TYPE http_server_request_duration_seconds histogram",
        "# HELP checkout_fault_mode 1 for the fault mode currently in effect.",
        "# TYPE checkout_fault_mode gauge",
        "# HELP checkout_process_start_timestamp_seconds Unix time when this process started.",
        "# TYPE checkout_process_start_timestamp_seconds gauge",
    ]
    for (route, method, status_class), value in sorted(counts.items()):
        lines.append(
            "http_server_requests_total{"
            f'route="{route}",method="{method}",status_class="{status_class}"'
            f"}} {value}"
        )
    for (route, method), hist in sorted(hists.items()):
        base = f'route="{route}",method="{method}"'
        for _, label in BUCKETS:
            lines.append(
                "http_server_request_duration_seconds_bucket{"
                f'{base},le="{label}"}} {hist["buckets"][label]}'
            )
        lines.append(
            "http_server_request_duration_seconds_bucket{"
            f'{base},le="+Inf"}} {hist["count"]}'
        )
        lines.append(f"http_server_request_duration_seconds_sum{{{base}}} {hist['sum']}")
        lines.append(
            f"http_server_request_duration_seconds_count{{{base}}} {hist['count']}"
        )
    lines.append(f'checkout_fault_mode{{mode="{mode}"}} 1')
    lines.append(f"checkout_process_start_timestamp_seconds {_STARTED:.3f}")
    lines.append("")
    return "\n".join(lines)


def set_fault(mode: str) -> None:
    global _fault_mode
    with _lock:
        _fault_mode = mode


def current_fault() -> str:
    with _lock:
        return _fault_mode


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt: str, *args) -> None:
        # Access lines are not the telemetry contract. The JSON log is.
        return

    def _send(self, status: int, body: bytes, content_type: str, trace_id: str | None) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        if trace_id:
            self.send_header("X-Trace-Id", trace_id)
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:  # noqa: N802
        path = self.path.split("?", 1)[0]
        if path == "/health":
            started = time.monotonic()
            body = b"ok\n"
            self._send(200, body, "text/plain; charset=utf-8", None)
            observe("/health", "GET", "2xx", time.monotonic() - started)
            return
        if path == "/metrics":
            body = render_metrics().encode()
            self._send(200, body, "text/plain; version=0.0.4; charset=utf-8", None)
            return
        body = b'{"error":"not found"}\n'
        self._send(404, body, "application/json", None)

    def do_POST(self) -> None:  # noqa: N802
        path = self.path.split("?", 1)[0]
        raw = self._read_body()
        if raw is None:
            return
        if path == "/admin/fault":
            self._fault(raw)
            return
        if path != "/checkout":
            body = b'{"error":"not found"}\n'
            self._send(404, body, "application/json", None)
            return
        self._checkout()

    def _read_body(self) -> bytes | None:
        raw_length = self.headers.get("Content-Length", "0") or "0"
        try:
            length = int(raw_length)
        except ValueError:
            self._send(400, b'{"error":"bad content length"}\n', "application/json", None)
            return None
        if length < 0 or length > _MAX_BODY:
            self.close_connection = True
            self._send(413, b'{"error":"body too large"}\n', "application/json", None)
            return None
        return self.rfile.read(length) if length else b""

    def _fault(self, raw: bytes) -> None:
        supplied = self.headers.get("X-Edge-Token", "")
        if not TOKEN or not supplied or not hmac.compare_digest(supplied, TOKEN):
            self._send(401, b'{"error":"unauthorized"}\n', "application/json", None)
            log("warn", "rejected fault change")
            return
        try:
            payload = json.loads(raw.decode() or "{}")
            mode = payload["mode"]
        except (json.JSONDecodeError, KeyError, UnicodeDecodeError):
            self._send(400, b'{"error":"invalid json"}\n', "application/json", None)
            return
        if mode not in {"off", "errors", "latency", "both"}:
            self._send(400, b'{"error":"unknown mode"}\n', "application/json", None)
            return
        set_fault(mode)
        log("warn", "fault mode changed", fault_mode=mode)
        body = json.dumps({"mode": mode}, separators=(",", ":")).encode()
        self._send(200, body, "application/json", None)

    def _checkout(self) -> None:
        started = time.monotonic()
        trace_id = uuid.uuid4().hex
        mode = current_fault()
        if mode in {"latency", "both"}:
            time.sleep(0.8)
        failed = mode in {"errors", "both"}
        status = 500 if failed else 200
        status_class = "5xx" if failed else "2xx"
        duration = time.monotonic() - started
        observe("/checkout", "POST", status_class, duration)
        log(
            "error" if failed else "info",
            "checkout failed" if failed else "checkout completed",
            trace_id=trace_id,
            route="/checkout",
            status_class=status_class,
            duration_ms=round(duration * 1000, 1),
            fault_mode=mode,
        )
        body = json.dumps(
            {"status": "error" if failed else "ok", "trace_id": trace_id},
            separators=(",", ":"),
        ).encode()
        self._send(status, body, "application/json", trace_id)


def loadgen() -> None:
    import urllib.error
    import urllib.request

    time.sleep(0.5)
    while True:
        request = urllib.request.Request(
            f"http://127.0.0.1:{PORT}/checkout",
            data=b"{}",
            method="POST",
        )
        try:
            with urllib.request.urlopen(request, timeout=5) as response:
                response.read()
        except (urllib.error.URLError, TimeoutError, ConnectionError):
            # A 500 still passed through _checkout and was measured.
            pass
        time.sleep(LOADGEN_INTERVAL)


def main() -> None:
    if not TOKEN:
        raise SystemExit("EDGE_TOKEN is required")
    if LOADGEN_INTERVAL > 0:
        threading.Thread(target=loadgen, name="loadgen", daemon=True).start()
    server = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    log("info", "checkout-edge listening", port=PORT, loadgen_interval=LOADGEN_INTERVAL)
    server.serve_forever()


if __name__ == "__main__":
    main()
