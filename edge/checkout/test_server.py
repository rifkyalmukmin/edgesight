#!/usr/bin/env python3
"""Unit checks for the checkout exposition, fault token, and body cap."""

from __future__ import annotations

import os
import threading
import unittest
import urllib.error
import urllib.request

os.environ.setdefault("EDGE_TOKEN", "edgesight-test-token")
os.environ.setdefault("LOADGEN_INTERVAL", "0")
os.environ.setdefault("PORT", "18081")

import server  # noqa: E402


TOKEN = os.environ["EDGE_TOKEN"]
PORT = int(os.environ["PORT"])


def _request(path: str, method: str = "GET", data: bytes | None = None, headers: dict | None = None):
    req = urllib.request.Request(f"http://127.0.0.1:{PORT}{path}", data=data, method=method)
    for key, value in (headers or {}).items():
        req.add_header(key, value)
    try:
        with urllib.request.urlopen(req, timeout=3) as response:
            return response.status, response.read()
    except urllib.error.HTTPError as exc:
        return exc.code, exc.read()


class CheckoutTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls._httpd = server.ThreadingHTTPServer(("127.0.0.1", PORT), server.Handler)
        cls._thread = threading.Thread(target=cls._httpd.serve_forever, daemon=True)
        cls._thread.start()

    @classmethod
    def tearDownClass(cls) -> None:
        cls._httpd.shutdown()

    def test_metrics_golden_shape(self) -> None:
        status, _ = _request("/checkout", "POST", b"{}")
        self.assertEqual(status, 200)
        _, body = _request("/metrics")
        text = body.decode()
        names = []
        for line in text.splitlines():
            if line.startswith("#") or not line:
                continue
            names.append(line.split("{", 1)[0].split(" ", 1)[0])
        self.assertEqual(
            names,
            [
                "http_server_requests_total",
                "http_server_request_duration_seconds_bucket",
                "http_server_request_duration_seconds_bucket",
                "http_server_request_duration_seconds_bucket",
                "http_server_request_duration_seconds_bucket",
                "http_server_request_duration_seconds_bucket",
                "http_server_request_duration_seconds_bucket",
                "http_server_request_duration_seconds_bucket",
                "http_server_request_duration_seconds_sum",
                "http_server_request_duration_seconds_count",
                "checkout_fault_mode",
                "checkout_process_start_timestamp_seconds",
            ],
        )
        for label in ('le="0.05"', 'le="0.1"', 'le="0.25"', 'le="0.4"', 'le="1"', 'le="2.5"', 'le="+Inf"'):
            self.assertIn(label, text)
        self.assertIn('http_server_requests_total{route="/checkout",method="POST",status_class="2xx"} 1', text)
        self.assertIn('checkout_fault_mode{mode="off"} 1', text)
        self.assertRegex(text, r"checkout_process_start_timestamp_seconds \d+\.\d+")

    def test_fault_token(self) -> None:
        missing, _ = _request("/admin/fault", "POST", b'{"mode":"off"}')
        self.assertEqual(missing, 401)
        wrong, _ = _request(
            "/admin/fault",
            "POST",
            b'{"mode":"off"}',
            {"X-Edge-Token": "not-the-token"},
        )
        self.assertEqual(wrong, 401)
        ok, body = _request(
            "/admin/fault",
            "POST",
            b'{"mode":"off"}',
            {"X-Edge-Token": TOKEN},
        )
        self.assertEqual(ok, 200)
        self.assertIn(b'"mode":"off"', body)

    def test_body_limit(self) -> None:
        status, body = _request("/checkout", "POST", b"x" * 5000)
        self.assertEqual(status, 413)
        self.assertIn(b"body too large", body)
        bad, _ = _request("/checkout", "POST", b"{}", {"Content-Length": "nope"})
        self.assertEqual(bad, 400)


if __name__ == "__main__":
    unittest.main()
