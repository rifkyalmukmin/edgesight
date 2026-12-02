# Security

EdgeSight is a student lab on free-tier VMs and a home network. This file is the threat list those choices imply.

## What is exposed

| Surface | Who can reach it | Gate |
| --- | --- | --- |
| GCP and AWS ports 80 and 443 | Internet | Caddy, TLS, then basic auth on ingest paths |
| Grafana | Internet, via the observe name | Grafana login. Caddy does not add a second password |
| Prometheus query and Alertmanager | Internet, via the metrics name | Viewer basic auth |
| Remote write and Loki push | Internet, via the two names | Ingest basic auth, then 300 requests per minute per source IP |
| Checkout port 8080 | `127.0.0.1` on the Pi, or one LAN address if `CHECKOUT_BIND` is set | No auth on `/checkout`. `/admin/fault` needs `EDGE_TOKEN` |
| Alloy UI | `127.0.0.1:12345` on the Pi | Not published |
| SSH | Operator IP | Keys. Password login is turned off in the Pi steps |

Prometheus, Loki, Grafana, and Alertmanager ports are not in the cloud firewall. They are reachable only through Caddy.

## Accepted risks

Basic auth over TLS is the ingest and query gate. There is no mutual TLS. A stolen ingest password can write samples and log lines until it is rotated in both `.env` files and Caddy is recreated. A stolen viewer password can read metrics and open Alertmanager.

The Pi is behind NAT. The cloud cannot scrape it, which is why Alloy pushes. The same fact means a compromise of the ingest password is not limited to one private network.

Loki runs with `auth_enabled: false`. The push password is enforced only by Caddy. Anything that can reach `loki:3100` on the Docker network can write logs.

`EDGE_TOKEN`, the ingest passwords, and the viewer password are static shared secrets. They are not in git. They do not expire.

Demo alerts are routed away from Discord. A hand-edited Alertmanager config can put them back on the paging webhook.

## Not in this version

Mutual TLS from the Pi to Caddy. Basic auth stays until that exists.

A scheduled, encrypted, off-site copy of Prometheus and Loki. `scripts/backup-volume.sh` makes a consistent tar only while the container is stopped, and only onto a disk you choose. The script does not upload it, encrypt it, or run on a timer. Dashboards and rules are in git, which is the copy that survives a lost VM.

Grafana single sign-on. The admin password in `cloud/aws/.env` is the login.

## Reporting

This is a personal portfolio. If you are reviewing the design, the questions above are the ones the author should be able to answer.
