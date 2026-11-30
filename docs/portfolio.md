# Portfolio and interview

## What a reviewer should understand in one minute

A store checkout runs on a Raspberry Pi because that is where the store is. The Pi is behind NAT, so the central Prometheus cannot scrape it. Grafana Alloy scrapes on the LAN and remote-writes to GCP. Logs go to Loki on AWS because each free VM has 1 GB of RAM and GCP only includes 1 GB of monthly egress. Pages fire when the checkout error budget burns, on two time windows at once. A WAN cut buffers metrics on disk and pages only when the central view has been blind for 15 minutes.

## Screenshots to take

Take these after a real run, and crop out passwords and webhook URLs.

1. `docker compose ps` on the Pi, the GCP VM, and the AWS VM.
2. Grafana SLO dashboard during healthy traffic, refresh off, time range visible.
3. The same dashboard during `"mode":"both"`, with the demo alert list in Alertmanager.
4. One error log line and the PromQL or LogQL that finds its `trace_id`. Show that `trace_id` is not a label on the Loki stream.
5. `prometheus_tsdb_head_series` and the Alloy keep-list side by side.
6. During the iptables cut: `samples_pending` on the Pi, and `EdgeTelemetryMissing` on Alertmanager.
7. After restore: the checkout rate continuous across the cut, plus the Prometheus log line if any sample was rejected as too old.
8. GCP billing report grouped by SKU, showing the VM hours at $0 and whatever the IPv4 line actually was.
9. The `promtool test rules` output from `sh scripts/check.sh` or the GitHub Action.

## How to write the project story

Use this shape. Keep the numbers you actually measured; do not invent a production incident count.

1. **Context.** One sentence on the company shape: checkout at the edge and in the cloud, metrics and logs separated, pages tied to CPU.
2. **Constraint.** Free tiers in 2026 are 1 GB VMs. Say what you refused to run (the full stack on one box, k3s on those VMs, cAdvisor) and why.
3. **Design.** NAT forces remote write. Two passwords separate ingest from query. The WAL plus the out-of-order window is the reliability mechanism.
4. **SLO.** 99.5% availability and 95% under 400ms. Quote one burn rate in words: "7.2% errors for an hour consumes about 2% of the monthly budget, and the 5-minute window has to agree before it pages."
5. **Evidence.** The drill results from your screenshots. Include one thing that failed the first time (certificate, architecture mismatch, empty 30-day panel) and the fix.
6. **Limit.** Logs do not have the same disk buffer as metrics. AWS free plan ends. You know both.

## CV lines

English:

- Built EdgeSight, a hybrid observability path for an edge checkout: Grafana Alloy on a Raspberry Pi 4 remote-writes Prometheus metrics to GCP and ships logs to Loki on AWS, with TLS and separate ingest and query credentials.
- Defined a 99.5% checkout availability SLO and a 95% / 400ms latency SLO, and paged on multi-window error-budget burn rather than host CPU.
- Kept a 1 GB free-tier Prometheus inside a few hundred series by dropping high-cardinality labels and exporters, and covered WAN cuts with a disk WAL plus a two-hour out-of-order acceptance window.

Indonesian:

- Membangun EdgeSight, jalur observability hybrid untuk checkout di edge: Grafana Alloy di Raspberry Pi 4 melakukan remote write metrik ke GCP dan mengirim log ke Loki di AWS, dengan TLS serta kredensial ingest dan query yang terpisah.
- Menetapkan SLO ketersediaan checkout 99,5% dan latensi 95% di bawah 400ms, dengan paging berbasis burn rate error budget, bukan berbasis CPU.
- Menjaga Prometheus di VM gratis 1 GB pada ratusan series dengan membuang label dan exporter berkardinalitas tinggi, serta menutup putusnya WAN dengan WAL di disk dan jendela out-of-order dua jam.

## Interview answers

**Why remote write instead of letting Prometheus scrape the Pi?**
The store network is a home NAT. GCP has no route to port 9100 on the Pi. Alloy pulls locally, where pull still tells you the target is down, and pushes the result out. The central `up` series going stale is the signal that the push path, not just the process, has failed.

**Why is the fast page at 7.2% and not at 0.5%?**
0.5% is the monthly budget, not an incident threshold. `14.4 * 0.005 = 0.072`. One hour at that rate spends about 2% of the 30-day budget. The 5-minute window has to be over the same line, so a resolved spike does not page.

**Your demo alert fires at 5% in two minutes. Isn't that cheating?**
It is a second rule group, labeled `demo="true"`, so a review can see Alertmanager, Discord, and the dashboard in one sitting. The production rule is the one `promtool` tests at the one-hour window. I would not ship the demo group to a real pager.

**What happens to samples while the Pi is offline?**
Alloy writes them to a WAL before it gets a 2xx. `max_keepalive_time` is 4 hours, with the caveat that truncation can drop unsent segments sooner. On restore they are sent with the original timestamps. Prometheus accepts late samples for 2 hours. I measured this with an iptables rule against the GCP address only, so SSH stayed up.

**Why can metrics survive a cut that logs might not?**
The metric WAL is a stable Alloy feature. The Loki client's disk WAL is experimental in Alloy 1.22, so I left it off. At one checkout every two seconds the in-memory retry covers a short blip. I would rather state that limit than enable an experimental flag and call it production.

**Why two clouds?**
Each free VM is 1 GB. Prometheus and Loki plus Grafana do not fit together. Log queries are the bulky ones, and GCP's always-free egress is 1 GB/month, so Loki and Grafana live on AWS and the dashboard refresh stays off. The AWS free plan ends; the dashboards and rules are in git, and the metrics tier on GCP is the one that remains.

**Why not cAdvisor, and why not an OpenTelemetry SDK in the app?**
The SLI is the checkout result, which the process already knows. cAdvisor would spend the series budget on container metadata that does not change the page decision. Alloy is already the OpenTelemetry Collector distribution; a later service can push OTLP without changing the remote-write path. The first service uses a Prometheus text file so the SLO does not depend on an extra SDK.

**How do you stop a label from taking down the 1 GB VM?**
The keep-list is allow-by-regex, not deny-by-name. A new metric is dropped until I add it. `trace_id` stays in the log line. I watch `prometheus_tsdb_head_series` and the process RSS against a 420 MB container limit and a Go memory limit of 380 MiB.

**Walk through a checkout that returned 500.**
The load generator or my curl hits `POST /checkout`. The handler records `status_class="5xx"`, writes one JSON line with a `trace_id`, and returns that id in a header. Alloy remote-writes the counter and pushes the line. The 5-minute error ratio crosses 5%, and two minutes later the demo page fires. I paste the id into `{service="checkout-edge"} | json | trace_id="..."`. The production burn rule is the same data with a harder window.

**What did you deliberately not build?**
A second Prometheus, k3s on the free VMs, exemplar-to-trace via Tempo, and paging on CPU. Tempo and a log disk-WAL are the next steps if the VM is bigger. They are not required to defend the SLO design.
