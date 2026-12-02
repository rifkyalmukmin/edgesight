# EdgeSight

**Unified hybrid observability for an e-commerce checkout that lives on a store LAN.**

A Raspberry Pi 4 runs the checkout service and the collector. Metrics land on a GCP Always Free VM. Logs and Grafana land on an AWS free-plan VM. Pages fire on SLO burn, not on CPU.

The Pi sits behind a home NAT, so the cloud cannot scrape it. Alloy scrapes locally, writes a disk WAL, and pushes over HTTPS.

[Architecture](docs/architecture.md) · [Operations](docs/operations.md) · [Portfolio / CV / interview](docs/portfolio.md)

---

## Why this exists

A SaaS e-commerce company runs checkout in stores as well as in the cloud. Metrics and logs live in different tools. On-call is full of CPU alerts, while a failed checkout can sit undetected. Mean time to detect and mean time to repair stay high because nobody can tell, from one screen, whether a user is actually affected.

EdgeSight is the smallest system that makes that failure visible on hardware a student can actually run:

| Constraint | Consequence |
| --- | --- |
| Store network is NAT | Central Prometheus cannot pull. The Pi must push. |
| GCP Always Free is 1 GB RAM and 1 GB monthly egress | Prometheus and Alertmanager only. Dashboard refresh stays off. |
| AWS free plan is also 1 GB RAM, and it ends | Loki and Grafana here. Dashboards live in git, not on that disk. |
| Raspberry Pi 4 has 4 GB | Workload plus collector. Not the central stack. |

---

## Architecture

```mermaid
flowchart TB
  subgraph edge [Raspberry Pi 4 — store LAN]
    load[Load generator]
    app[checkout-edge]
    alloy[Grafana Alloy]
    wal[(Metric WAL)]
    load --> app
    app -->|scrape| alloy
    app -->|JSON logs| alloy
    alloy --> wal
  end

  subgraph gcp [GCP e2-micro — metrics]
    caddyG[Caddy TLS]
    prom[Prometheus 3.16]
    am[Alertmanager]
    caddyG --> prom
    prom --> am
  end

  subgraph aws [AWS t4g.micro — logs and UI]
    caddyA[Caddy TLS]
    loki[Loki 3.7]
    graf[Grafana 13.3]
    caddyA --> loki
    caddyA --> graf
    graf --> loki
  end

  wal -->|HTTPS remote write| caddyG
  alloy -->|HTTPS log push| caddyA
  graf -->|PromQL over HTTPS| caddyG
  am --> notify[Discord + Healthchecks]
```

Pull stays on the store LAN. Push is the only thing that crosses the internet.

Two passwords, on purpose:

| Credential | Who has it | What it can do |
| --- | --- | --- |
| Ingest | the Pi | `POST /api/v1/write` and Loki push only |
| Viewer | Grafana and you | query Prometheus and open Alertmanager |

Port 9090, 3100, 3000, and 9093 stay off the cloud firewall. Caddy is the TLS endpoint. Do not add a load balancer.

---

## SLI, SLO, error budget

An SLI measures user harm. An SLO is the target. The error budget is how much harm the target still allows.

| SLI | Good event | SLO | 30-day budget |
| --- | --- | --- | --- |
| Availability | `POST /checkout` is not HTTP 5xx | 99.5% | 0.5% of requests ≈ 3 h 36 m of total failure |
| Latency | `POST /checkout` finishes in 400 ms | 95% | 5% of requests may be slower |
| Telemetry | checkout samples from `edge-store-01` keep arriving | page after 15 minutes missing | Pi WAL is designed to cover about 4 hours |

`4xx` does not spend the availability budget. CPU does not page.

0.5% is the **monthly** budget, not an incident threshold. Production pages use two windows at once (SRE workbook burn rates). Availability budget ratio `b = 0.005`:

| Alert | Windows | Error ratio | Severity |
| --- | --- | --- | --- |
| Fast burn | 1 h and 5 m at 14.4× | 7.2% | page |
| Slow burn | 6 h and 30 m at 6× | 3% | page |
| Ticket 1 d | 1 d and 2 h at 3× | 1.5% | ticket |
| Ticket 3 d | 3 d and 6 h at 1× | 0.5% | ticket |

`CheckoutAvailabilityDemo` (`demo="true"`) fires when the 5-minute error ratio stays above 5% for 2 minutes, so a live review can see the pipeline in Alertmanager. That receiver has no Discord webhook. Each checkout alert carries the Grafana dashboard URL and a LogQL line. Replace `YOURNAME` and paste `X-Trace-Id` over `PASTE`.

`Watchdog` is `vector(1)` and is routed to a dead-man's switch, never to Discord.

Rules and tests: [`cloud/gcp/prometheus/rules/slo.yml`](cloud/gcp/prometheus/rules/slo.yml), [`cloud/gcp/prometheus/tests/slo_test.yml`](cloud/gcp/prometheus/tests/slo_test.yml).

---

## Stack

| Piece | Choice | Why |
| --- | --- | --- |
| Edge collector | Grafana Alloy 1.22 | Promtail reached end of life on 2 March 2026. One process does scrape, remote write, and log push |
| Edge workload | `checkout-edge` (Python) | Owns the SLI histogram. Fault modes `errors`, `latency`, `both` for demos |
| Host metrics | Alloy unix exporter, keep-list | No cAdvisor. Container metadata would blow the 1 GB Prometheus |
| Metrics | Prometheus 3.16, `--web.enable-remote-write-receiver` | System of record. `out_of_order_time_window: 2h` accepts WAL replay |
| Alerts | Alertmanager | Discord for pages, Healthchecks for Watchdog |
| Logs | Loki 3.7 filesystem | Labels are `service`, `site`, `env`, `level`. `trace_id` is a JSON field, not a label |
| UI | Grafana OSS 13.3 | Provisioned dashboard and datasources |
| TLS | Caddy + DuckDNS + Let's Encrypt | Home IP is dynamic. No paid domain required |
| k3s | Laptop only (`cloud/k3s/`) | A 1 GB VM cannot also run a control plane |

Each image keeps its tag and is also pinned to the multi-arch digest, so a laptop, a Pi, and both VMs resolve the same bytes. Grafana is `grafana/grafana` (OSS). The `grafana/grafana-oss` repository has no `13.3.2` tag.

---

## Repository layout

```
edge/                      Raspberry Pi: checkout + Alloy
  checkout/                SLO-instrumented checkout service
  alloy/config.alloy       scrape, keep-list, remote write, log push
  docker-compose.yml
cloud/gcp/                 Prometheus, Alertmanager, Caddy
  prometheus/rules/        recording rules and burn-rate alerts
  prometheus/tests/        promtool unit tests
cloud/aws/                 Loki, Grafana, Caddy
  grafana/dashboards/      SLO dashboard (refresh off)
cloud/k3s/                 same Prometheus, for k3d on a laptop
docs/architecture.md       problem, SLOs, trade-offs
docs/operations.md         VM build, Pi hardening, drills, troubleshooting
docs/portfolio.md          screenshots, write-up, CV, interview answers
scripts/check.sh           local validation
.github/workflows/check.yml checkout test + promtool
```

Secrets live in `.env` files. Those files are gitignored. Copy the matching `.env.example`.

---

## Cost boundary

Set a **$5 GCP budget** and a **$1 AWS budget** before creating any VM.

| Piece | What stays free | What starts billing |
| --- | --- | --- |
| GCP e2-micro | One VM for the whole month, 30 GB `pd-standard`, in `us-central1`, `us-west1`, or `us-east1` | A second VM, any other region, Balanced or SSD disk, a load balancer |
| GCP network | 1 GB outbound from North America per month | Grafana left on auto-refresh (queries leave GCP) |
| GCP IPv4 | Confirm on the first bill | A public IPv4 is often billed even while VM hours are free |
| AWS free plan | Credits for a new account, up to 6 months | NAT gateway, extra disk, second instance. After the plan ends the account is suspended |
| AWS instance | One `t4g.micro` or `t3.micro`, 12 GB gp3 | Anything larger |

---

## Quick start (local checks)

Needs Python 3.10+ and Docker.

```bash
git clone https://github.com/rifkyalmukmin/edgesight.git
cd edgesight
make check
```

This validates the checkout service, Compose files, Prometheus config, Loki config, 22 recording/alert rules, three `promtool` tests, Alloy 1.22, Caddy, Alertmanager, and a volume backup round trip.

GitHub Actions runs `scripts/check.sh` on every push.

---

## Laptop lab

No Pi and no cloud account. This runs checkout and Alloy on the laptop and points them at a local Prometheus and Loki. It is not the production split.

```bash
cp edge/.env.example edge/.env
docker compose -f edge/docker-compose.yml -f edge/docker-compose.lab.yml up -d --build
```

`http://127.0.0.1:9090` is Prometheus. `http://127.0.0.1:3100` is Loki. Checkout is on `127.0.0.1:8080`. Stop it with `docker compose -f edge/docker-compose.yml -f edge/docker-compose.lab.yml down`.

---

## Deploy (three machines)

Full command list, firewall rules, and troubleshooting: **[docs/operations.md](docs/operations.md)**.

1. Create two DuckDNS names (`YOURNAME-metrics`, `YOURNAME-observe`) and both billing budgets.
2. GCP `e2-micro`, Ubuntu 24.04, **Standard** disk, region `us-central1`. Bring up `cloud/gcp`.
3. One AWS `t4g.micro` or `t3.micro`. Bring up `cloud/aws`.
4. Raspberry Pi OS Lite **64-bit**. Harden SSH, enable NTP, no port-forward of 22 or 8080. Bring up `edge/`.
5. Confirm ingest vs viewer:

```bash
curl -s -o /dev/null -w '%{http_code}\n' https://YOURNAME-metrics.duckdns.org/-/healthy
curl -s -o /dev/null -w '%{http_code}\n' -u viewer:VIEWER_PASSWORD https://YOURNAME-metrics.duckdns.org/-/healthy
curl -s -o /dev/null -w '%{http_code}\n' -u ingest:INGEST_PASSWORD -X POST https://YOURNAME-metrics.duckdns.org/api/v1/write
```

Expected: `401`, then `200`, then `400`. The `400` is an empty remote-write body. Auth already succeeded.

---

## Demo drills

Wait five minutes of healthy traffic first.

```bash
# Spend the availability SLO (every generated checkout is HTTP 500)
curl -s -X POST http://127.0.0.1:8080/admin/fault \
  -H "X-Edge-Token: $EDGE_TOKEN" \
  -H 'Content-Type: application/json' \
  --data '{"mode":"errors"}'

# Spend the latency SLO only (800 ms, HTTP 200)
# {"mode":"latency"}

# Both
# {"mode":"both"}

# Restore
# {"mode":"off"}
```

`CheckoutAvailabilityDemo` fires in about two minutes. The production fast-burn rule needs the 1-hour window; that difference is the point of the demo.

WAN cut (SSH stays up):

```bash
GCP_IP=$(dig +short YOURNAME-metrics.duckdns.org | head -n1)
sudo iptables -I OUTPUT -p tcp -d "$GCP_IP" --dport 443 -j REJECT
# pending samples climb on the Pi: curl http://127.0.0.1:12345/metrics
sudo iptables -D OUTPUT -p tcp -d "$GCP_IP" --dport 443 -j REJECT
```

Correlate one request: copy `X-Trace-Id` from the checkout response, then in Loki:

```logql
{service="checkout-edge"} | json | trace_id="PASTE"
```

`trace_id` is not a Prometheus or Loki label. Cardinality stays in the log line.

---

## Security and reliability (defaults)

- TLS everywhere that leaves the LAN. Let's Encrypt via Caddy.
- Separate ingest and query credentials.
- Remote write and Loki push are limited to 300 requests per minute per source IP. A flood gets HTTP 429. Grafana itself is not on that limit.
- Metric keep-list is allow-by-regex. A new series is dropped until it is added on purpose.
- Alloy metric WAL `max_keepalive_time` is 4 hours (truncation can drop unsent segments sooner). Prometheus accepts late samples for 2 hours.
- Loki client disk WAL is experimental in Alloy 1.22, so it is off. Log loss on a long AWS cut is a stated limit. The SLO is computed from metrics.
- The fault endpoint compares `EDGE_TOKEN` in constant time, and checkout rejects a body larger than 4 KB.
- Checkout is published on `127.0.0.1` unless `CHECKOUT_BIND` is set to one LAN address. It is not published on every interface.
- Alloy reads checkout logs from a shared volume. It does not mount the Docker socket and it does not run as root.
- Container json logs capped at 10 MB × 3. The checkout log file rotates at 8 MB. Journal on the Pi capped at 100 MB.
- Grafana dashboard refresh defaults to off so the GCP 1 GB egress cap is not spent by an idle tab.
- Prometheus and Loki are backed up only while their containers are stopped. `scripts/backup-volume.sh` refuses a live volume. Dashboards stay in git.

---

## Documentation

| Doc | Contents |
| --- | --- |
| [docs/architecture.md](docs/architecture.md) | Problem, SLI/SLO math, data flow, why the stack is split, self-monitoring |
| [docs/operations.md](docs/operations.md) | GCP / AWS / Pi build, incident drills, troubleshooting table |
| [docs/portfolio.md](docs/portfolio.md) | Screenshot list, project story, CV bullets (EN/ID), interview answers |
| [SECURITY.md](SECURITY.md) | Exposed surfaces, accepted risks, and what is not built yet |

---

## What this project refuses to do

- Run Prometheus + Loki + Grafana on the Pi or on a 1 GB VM.
- Page on CPU.
- Put `trace_id` or `user_id` on a metric label.
- Open the TSDB or Grafana ports on a security group.
- Treat the AWS free-plan disk as the only copy of a dashboard.

---

## License

Personal portfolio project. Source in this repository is provided as-is for learning and hiring review.
