# Architecture

## The problem

An e-commerce company runs checkout in stores as well as in the cloud. Metrics and logs are collected by different tools. The on-call channel is full of CPU and disk alerts, while a failed checkout can sit undetected. Mean time to detect and mean time to repair are both high because the person on call has to jump between systems to decide whether a user is actually affected.

EdgeSight is the smallest system that makes that failure mode visible. One store is a Raspberry Pi. The central view is split across the two free clouds that fit in a student account in 2026.

## SLI, SLO, error budget

An SLI is a measurement of user harm. An SLO is the target for that measurement. The error budget is the quantity of harm the target still allows. For a 30-day window the availability budget is:

`0.005 * 30 days = 3.6 hours` of the equivalent of every checkout failing.

The latency target is a product choice: 400ms is "the payment screen still feels immediate on a store LAN." It is not a universal SRE number. Changing it means changing the histogram bucket `le="0.4"` and the slow-ratio rules together.

| Signal | Good event | Valid event | SLO | Budget ratio |
| --- | --- | --- | --- | --- |
| Availability | `POST /checkout` with status class `2xx` or `4xx` | every completed `POST /checkout` | 99.5% | 0.005 |
| Latency | duration `<= 400ms` | every completed `POST /checkout` | 95% | 0.05 |
| Telemetry freshness | a checkout sample has arrived recently | wall clock | page after 15 minutes missing | the WAL covers the gap |

Client errors (`4xx`) are not availability failures. They are a product signal. Only `5xx` spends the availability budget. A request can spend both the latency budget and the availability budget; the two SLOs are separate promises.

Checkout counters live in the process. A restart sets them back to zero, so the 30-day panels only cover the current process. `checkout_process_start_timestamp_seconds` is that process's start time. Burn-rate alerts use short windows and stay meaningful after a restart.

CPU, memory, and a single container restart are diagnostic charts. They do not page. The one infrastructure page is `EdgeTelemetryMissing`, because while it is firing the availability SLO is blind. It waits 15 minutes so a home Wi-Fi blip does not page. `EdgeDiskFullIn24h` is a ticket: a full SD card destroys the buffer that makes the WAN cut survivable.

### Burn rates

The paging rule is not "error ratio > 0.5%." That ratio is the monthly target. A short burst above it is how the budget is supposed to be spent. The page fires when the burn is fast on a long window and still happening on a short window.

Availability budget ratio `b = 0.005`.

| Alert | Long window | Short window | Burn rate | Error ratio | Budget consumed by the long window | Severity |
| --- | --- | --- | --- | --- | --- | --- |
| `CheckoutAvailabilityFastBurn` | 1h | 5m | 14.4 | 7.2% | 2% | page |
| `CheckoutAvailabilitySlowBurn` | 6h | 30m | 6 | 3% | 5% | page |
| `CheckoutAvailabilityTicket1d` | 1d | 2h | 3 | 1.5% | 10% | ticket |
| `CheckoutAvailabilityTicket3d` | 3d | 6h | 1 | 0.5% | 10% | ticket |

Latency uses `b = 0.05`, so the fast page is 72% of requests slower than 400ms, and the 6-hour page is 30%.

Demo alerts are a different group. `CheckoutAvailabilityDemo` fires when the 5-minute error ratio stays above 5% for 2 minutes. Say that out loud in a review: the demo rule is how a human sees the pipeline work, and the burn-rate rule is what you would run in production. `promtool test rules` covers the demo page, the quiet success case, and the 1-hour fast burn. Alertmanager sends `demo="true"` to its own receiver, which has no Discord webhook, so a live review does not page the production channel.

`Watchdog` is `vector(1)`. It is always firing. Alertmanager routes `severity="none"` to a dead-man's switch (Healthchecks). Watchdog must not reach Discord, or the project recreates the alert noise it claims to remove.

## Data flow

```mermaid
flowchart TB
  subgraph edge [Raspberry Pi 4 - store LAN]
    load[Load generator inside checkout]
    app[checkout-edge]
    alloy[Grafana Alloy]
    wal[(Metric WAL on disk)]
    load --> app
    app -->|scrape localhost| alloy
    app -->|JSON logs on stdout| alloy
    alloy --> wal
  end

  subgraph gcp [GCP e2-micro - metrics and alerts]
    caddyG[Caddy TLS]
    prom[Prometheus]
    am[Alertmanager]
    caddyG -->|remote write and queries| prom
    prom --> am
  end

  subgraph aws [AWS t4g.micro - logs and Grafana]
    caddyA[Caddy TLS]
    loki[Loki]
    graf[Grafana]
    caddyA -->|log push| loki
    caddyA --> graf
    graf --> loki
  end

  wal -->|HTTPS remote write| caddyG
  alloy -->|HTTPS log push| caddyA
  graf -->|PromQL over HTTPS| caddyG
  am -->|Discord and Healthchecks| notify[Notification channels]
```

```mermaid
sequenceDiagram
  participant App as checkout-edge
  participant Alloy as Alloy
  participant WAL as WAL
  participant Prom as Prometheus on GCP

  App->>Alloy: sample every 30s
  Alloy->>WAL: append before send
  alt Path to GCP is up
    Alloy->>Prom: remote-write batch
    Prom-->>Alloy: 2xx
    Alloy->>WAL: keep only the unsent tail
  else Path to GCP is down
    Alloy->>WAL: hold up to about 4 hours
    Note over Prom: checkout series goes stale
    Prom->>Prom: EdgeTelemetryMissing after 15 minutes
  end
  Alloy->>Prom: replay with the original timestamps
```

Pull stays inside the store: Alloy scrapes the checkout process, the host, and itself. Push is the only thing that crosses the NAT. The same pattern is used for logs, aimed at AWS instead of GCP.

Grafana queries Loki over the Docker network on the AWS VM. It queries Prometheus over the public internet because the two tiers are different machines. That query path is the reason the GCP egress budget is 1 GB/month and the dashboard refresh defaults to off.

## Why the stack is split

GCP Always Free is one `e2-micro`: 1 GB RAM, 30 GB standard disk, and 1 GB of monthly egress, only in `us-central1`, `us-west1`, or `us-east1`. AWS free plan in 2026 is credits for about six months, and the free-eligible micro instances are also 1 GB. Neither machine can run Prometheus, Loki, and Grafana together without swapping itself into a bad demo.

| Tier | Runs | Why this tier |
| --- | --- | --- |
| GCP | Prometheus 3.16, Alertmanager, Caddy, node-exporter | The long-lived free VM. Metrics are the system of record and the rules are small |
| AWS | Loki 3.7, Grafana 13.3, Caddy | Log queries are bulky. Keeping them here keeps those bytes off the GCP egress cap. This tier can disappear when the free plan ends; the dashboards are in git |
| Pi 4, 4 GB | checkout-edge and Alloy 1.22 | The edge workload and the collector. About 250 MB of container limits, so the other 4 GB stays with the OS and the SD card |

Promtail is not used. It reached end of life on 2 March 2026. Alloy is the supported collector and it does metrics and logs in one process. cAdvisor is not used. The checkout SLI comes from the application's own histogram. cAdvisor on a Docker host often adds more than a thousand series, and the GCP Prometheus is capped near 400 MB. Host CPU and memory come from Alloy's Unix exporter, with a keep-list.

k3s is not installed on either free VM. The control plane would take the memory the TSDB needs. `cloud/k3s/` is the same Prometheus, packaged for a laptop cluster with k3d, after the live demo already works.

## Remote write, TLS, and replay

Caddy obtains a Let's Encrypt certificate for each DuckDNS name. Prometheus is bound to the Docker network. Port 9090 is not in the cloud firewall. The image is stock Caddy plus `caddy-ratelimit`. Remote write and the Loki push each allow 300 requests per minute per source IP. Grafana and Prometheus queries are not on that limit. Build the image on a laptop; the 1 GB VMs cannot compile it.

Two passwords, on purpose:

| Password | Who has it | What it can do |
| --- | --- | --- |
| Ingest | the Pi | `POST /api/v1/write` only |
| Viewer | Grafana and you | query Prometheus and open Alertmanager |

A stolen dashboard password cannot push samples.

Prometheus is started with `--web.enable-remote-write-receiver` and `storage.tsdb.out_of_order_time_window: 2h`. After a clean partition the replay is still in timestamp order, because nothing else wrote those series during the gap. The two-hour window covers clock skew and a retried batch that overlaps samples already stored. Alloy's WAL `max_keepalive_time` is 4 hours, and truncation can drop unsent data earlier than that. Treat "about 4 hours" as the design target, then measure it with the WAN drill.

Log delivery is at-least-once in memory, with retries. The on-disk Loki WAL in Alloy 1.22 is experimental, so it is not enabled. Checkout volume is one line every two seconds, so a short AWS blip stays inside the client queue. The source of truth for a longer cut is the container log on the Pi, which is capped at 10 MB times 3 files. That is a conscious limit: a multi-hour log outage can drop lines. The metric path is the one with the disk buffer, because the SLO is computed from metrics.

## Cardinality and time

Scrape and evaluation are 30 seconds. Remote-write shards are capped at 3. The Alloy keep-list allows the checkout histogram, a handful of host metrics, and the remote-write health metrics. `trace_id`, `order_id`, and `user_id` are not labels. `trace_id` is a field in the JSON log line. Loki labels are `service`, `site`, `env`, and `level`.

`site` and `env` on the edge series come from `SITE` and `ENV` in `edge/.env`. A second store is the same Alloy file with `SITE=edge-store-02`. The disk alert matches every `edge-*` site. The missing-telemetry alert follows whichever site was reporting and then stopped.

Expected active series from one Pi is a few hundred, not tens of thousands. `prometheus_tsdb_head_series` on the dashboard is the number to watch. If it climbs past roughly 2,000, stop and find the new label before raising the memory limit.

Timestamps are UTC in the log lines and in Prometheus. Grafana displays the browser zone, so a laptop in `Asia/Jakarta` shows WIB. The Pi timezone can be WIB for the human; it must still sync NTP, because clock skew is what makes remote write reject samples.

## Self-monitoring

| Question | Series |
| --- | --- |
| Is the edge process being scraped and shipped? | `up{job="checkout-edge",site="edge-store-01"}` |
| Is the WAL backing up? | `prometheus_remote_storage_samples_pending` on the Pi. During a cut this series itself cannot leave the Pi, so you read it on `127.0.0.1:12345` |
| Did the central TSDB accept late samples? | `prometheus_tsdb_out_of_order_samples_total` |
| Is the 1 GB VM about to be killed? | `process_resident_memory_bytes{job="prometheus"}` against the 420 MB limit |
| Is the pager alive? | `Watchdog` to Healthchecks |

## What this design refuses to do

- Run the whole stack on the Pi. A 4 GB Pi that also runs Prometheus, Loki, and Grafana is no longer an edge.
- Page on CPU.
- Put the only copy of a dashboard on the AWS disk. AWS free-plan data is not a long-term store. Prometheus and Loki volumes are archived with the VM stopped; the scripts refuse a live copy.
- Open port 3000, 3100, 9090, or 9093 in a security group.
- Spend the GCP egress budget on a 5-second dashboard refresh.
