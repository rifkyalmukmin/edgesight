# Operations

Build GCP first, then AWS, then the Pi. Each later step needs the previous URL to exist.

## 0. Budgets and names

1. Create two DuckDNS subdomains on one account, for example `YOURNAME-metrics` and `YOURNAME-observe`. One token can update both. Each VM updates only its own name.
2. In GCP Billing, create a budget at $5 for the project and send it to your email. Do this before the VM exists.
3. In AWS Billing, create a budget at $1. Use one instance only.
4. Generate passwords on your laptop:

```bash
openssl rand -base64 24
```

You need five secrets: Prometheus ingest, Prometheus viewer, Loki ingest, Grafana admin, and `EDGE_TOKEN`. The ingest password is the same value on the Pi and on the VM that receives that protocol. The viewer password is the same value in `cloud/gcp/.env` and `cloud/aws/.env`.

## 1. GCP metrics VM

Console path: Compute Engine, Create instance.

| Setting | Value |
| --- | --- |
| Region | `us-central1` (Iowa). `us-west1` and `us-east1` are the other free regions |
| Machine | `e2-micro` |
| Boot disk | Ubuntu 24.04 LTS, 30 GB, **Standard persistent disk** |
| Firewall | allow HTTP and HTTPS on this instance |
| Access | SSH via the browser or `gcloud` |

Do not attach a GPU, a second disk, or an external load balancer. Do not click Balanced disk. The default is often Balanced, and Balanced is billed from the first gigabyte.

If you use the CLI:

```bash
gcloud compute instances create edgesight-metrics \
  --zone=us-central1-a \
  --machine-type=e2-micro \
  --image-family=ubuntu-2404-lts-amd64 \
  --image-project=ubuntu-os-cloud \
  --boot-disk-size=30GB \
  --boot-disk-type=pd-standard \
  --tags=edgesight-web
```

Narrow SSH. Replace `MY_IP` with the address from `curl -4 ifconfig.me` on your laptop.

```bash
gcloud compute firewall-rules create edgesight-ssh \
  --direction=INGRESS --action=ALLOW --rules=tcp:22 \
  --target-tags=edgesight-web --source-ranges=MY_IP/32

gcloud compute firewall-rules create edgesight-web \
  --direction=INGRESS --action=ALLOW --rules=tcp:80,tcp:443 \
  --target-tags=edgesight-web --source-ranges=0.0.0.0/0
```

The default network often already has `default-allow-ssh` open to the world. Add your own SSH rule and confirm a second session works before you delete or narrow the default rule.

On the VM:

```bash
sudo apt-get update
sudo apt-get install -y ca-certificates curl git
curl -fsSL https://get.docker.com | sudo sh
sudo usermod -aG docker "$USER"
sudo fallocate -l 1G /swapfile
sudo chmod 600 /swapfile
sudo mkswap /swapfile
sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
timedatectl set-ntp true
```

Log out and back in so the docker group applies.

From the laptop, copy the repo (there is no `.env` yet):

```bash
rsync -av --exclude '.env' --exclude '.git' ./EdgeSight/ USER@GCP_IP:~/EdgeSight/
```

On the VM:

```bash
cd ~/EdgeSight/cloud/gcp
cp .env.example .env
```

Edit `.env`. Set `ACME_EMAIL` to a mailbox you read. Set `METRICS_DOMAIN` to `YOURNAME-metrics.duckdns.org` and `DUCKDNS_SUBDOMAIN` to `YOURNAME-metrics` without the suffix.

Point DNS at this VM before Caddy asks Let's Encrypt for a certificate. Run this on the VM:

```bash
curl -fsSL "https://www.duckdns.org/update?domains=YOURNAME-metrics&token=YOUR_TOKEN&ip="
dig +short YOURNAME-metrics.duckdns.org
curl -4 -fsSL ifconfig.me; echo
```

`dig` and `ifconfig.me` must show the same address.

Caddy in this repo is not the stock image. It includes a rate-limit module, and compiling that module needs more RAM than the VM has. Build it on the laptop, then load it on the VM. GCP is amd64:

```bash
PLATFORM=linux/amd64 sh scripts/build-caddy.sh
docker save edgesight-caddy:2.10 | ssh USER@GCP_IP 'docker load'
```

Then, on the VM:

```bash
docker compose up -d
docker compose ps
docker compose logs caddy --tail=80
```

The first certificate attempt needs port 80 reachable from the internet. A 200 from the healthy endpoint means TLS and the viewer password both work:

```bash
curl -s -o /dev/null -w '%{http_code}\n' https://YOURNAME-metrics.duckdns.org/-/healthy
curl -s -o /dev/null -w '%{http_code}\n' -u viewer:VIEWER_PASSWORD https://YOURNAME-metrics.duckdns.org/-/healthy
curl -s -o /dev/null -w '%{http_code}\n' -u ingest:INGEST_PASSWORD -X POST https://YOURNAME-metrics.duckdns.org/api/v1/write
```

Expected codes: `401`, then `200`, then `400`. The `400` is an empty remote-write body. Authentication has already succeeded. A `401` on the third command means the ingest password does not match `.env`.

Open `https://YOURNAME-metrics.duckdns.org/alertmanager/` with the viewer password. `Watchdog` should become firing within a minute. Discord stays empty until you set `DISCORD_WEBHOOK_URL` and run `docker compose up -d` again.

## 2. AWS observe VM

Use one instance.

| Setting | Value |
| --- | --- |
| Type | `t4g.micro` if you want Arm, or `t3.micro` if the free-plan picker only offers x86. Both are 1 GB |
| AMI | Ubuntu Server 24.04 LTS, matching the architecture of the type you picked |
| Storage | 12 GB gp3, delete on termination |
| Security group | TCP 22 from your IP. TCP 80 and 443 from anywhere. Nothing else |
| Public IP | enable the automatic public IPv4. Do not allocate a second Elastic IP |

Install Docker, NTP, and a smaller swap the same way as GCP, with `fallocate -l 512M`. Copy the repo. Then:

```bash
cd ~/EdgeSight/cloud/aws
cp .env.example .env
```

Set `OBSERVE_DOMAIN`, `DUCKDNS_SUBDOMAIN=YOURNAME-observe`, the Loki ingest password, the Grafana admin password, and the **same** viewer password and metrics domain you used on GCP.

Update DuckDNS from this VM, confirm `dig`, then load the same custom Caddy image. Use `linux/arm64` for `t4g.micro` and `linux/amd64` for `t3.micro`:

```bash
PLATFORM=linux/arm64 sh scripts/build-caddy.sh
docker save edgesight-caddy:2.10 | ssh USER@AWS_IP 'docker load'
```

On the VM:

```bash
docker compose up -d
docker compose logs caddy --tail=80
```

Checks:

```bash
curl -s -o /dev/null -w '%{http_code}\n' -u ingest:LOKI_PASSWORD \
  -H 'Content-Type: application/json' \
  -X POST https://YOURNAME-observe.duckdns.org/loki/api/v1/push \
  --data '{}'
```

`400` means auth worked and the body was not a valid Loki payload. `401` means the password does not match. Open `https://YOURNAME-observe.duckdns.org` and log in to Grafana. The folder `EdgeSight` should contain `EdgeSight checkout SLO`. The Prometheus datasource errors until the Pi has sent samples and the viewer password is correct; a direct check is Explore, Prometheus, query `up`.

Leave the dashboard refresh off. Each refresh is bytes leaving GCP.

## Laptop lab

Checkout and Alloy can run on the laptop before a Pi exists. The lab file adds a local Prometheus and Loki. Those two processes are not the cloud deployment.

```bash
cp edge/.env.example edge/.env
docker compose -f edge/docker-compose.yml -f edge/docker-compose.lab.yml up -d --build
curl -s http://127.0.0.1:8080/health
```

Prometheus is on `127.0.0.1:9090` and Loki is on `127.0.0.1:3100`. `docker compose -f edge/docker-compose.yml -f edge/docker-compose.lab.yml down` stops it.

## 3. Raspberry Pi 4

Use Raspberry Pi OS Lite, 64-bit. A 32-bit OS will not run the Arm64 Alloy image cleanly. The Pi in this design has 4 GB.

On the Pi, as your user:

```bash
sudo apt update
sudo apt full-upgrade -y
sudo apt install -y ca-certificates curl git ufw unattended-upgrades
sudo timedatectl set-timezone Asia/Jakarta
sudo timedatectl set-ntp true
timedatectl status
```

`System clock synchronized: yes` is required before you trust a latency graph.

SSH keys, in this order, from your laptop: `ssh-copy-id`. Open a second SSH session and confirm the key works. Only then, on the Pi:

```bash
sudo sed -i 's/^#\?PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config
sudo sed -i 's/^#\?KbdInteractiveAuthentication.*/KbdInteractiveAuthentication no/' /etc/ssh/sshd_config
sudo systemctl reload ssh
```

If the second session cannot log in, do not close the working one. Put `PasswordAuthentication yes` back.

Firewall. Docker later bypasses ufw for published container ports. Checkout listens on `127.0.0.1:8080` unless `CHECKOUT_BIND` in `edge/.env` is a LAN address of the Pi. Do not set that to `0.0.0.0`, and do not forward port 8080 on the router. Alloy scrapes the container network, so the published port is only for a human `curl`.

```bash
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow from 192.168.0.0/16 to any port 22 proto tcp
sudo ufw allow from 192.168.0.0/16 to any port 8080 proto tcp
sudo ufw enable
```

Journal cap, so the SD card is not the first disk to die:

```bash
sudo mkdir -p /etc/systemd/journald.conf.d
printf '[Journal]\nSystemMaxUse=100M\n' | sudo tee /etc/systemd/journald.conf.d/size.conf
sudo systemctl restart systemd-journald
```

Docker:

```bash
curl -fsSL https://get.docker.com | sudo sh
sudo usermod -aG docker "$USER"
```

Log out and back in. Copy the repo to the Pi. Then:

```bash
cd ~/EdgeSight/edge
cp .env.example .env
```

Set `EDGE_TOKEN`, both URLs, and the same ingest passwords as the VMs. `LOADGEN_INTERVAL=2` is about 43,000 checkout lines per day, which is a few tens of megabytes before Loki compresses them.

```bash
docker compose up -d --build
docker compose ps
curl -s -D - -o /dev/null -X POST http://127.0.0.1:8080/checkout --data '{}'
```

The response includes `X-Trace-Id`. Within about a minute, on Grafana Explore:

```promql
up{job="checkout-edge",site="edge-store-01"}
```

and in Loki:

```logql
{service="checkout-edge"} | json | trace_id="THE_ID"
```

Alloy's own UI is only on the Pi:

```bash
curl -s http://127.0.0.1:12345/metrics | grep prometheus_remote_storage_samples_pending
```

`prometheus_tsdb_head_series` on the GCP Prometheus UI should stay well under 2,000.

## 4. Incident drills

Wait at least five minutes of normal traffic before the first drill, so the 5-minute ratios exist.

### Checkout errors

On the Pi:

```bash
curl -s -X POST http://127.0.0.1:8080/admin/fault \
  -H "X-Edge-Token: $EDGE_TOKEN" \
  -H 'Content-Type: application/json' \
  --data '{"mode":"errors"}'
```

For the next few minutes every generated checkout is HTTP 500 and the log line is `"level":"error"`. After about two minutes `CheckoutAvailabilityDemo` fires. `CheckoutAvailabilityFastBurn` is the production page and needs the same condition on the 1-hour window, so it will not fire during a short review. That difference is the point.

Turn it off:

```bash
curl -s -X POST http://127.0.0.1:8080/admin/fault \
  -H "X-Edge-Token: $EDGE_TOKEN" \
  -H 'Content-Type: application/json' \
  --data '{"mode":"off"}'
```

### Latency without errors

`"mode":"latency"` sleeps 800ms and returns 200. Availability stays healthy. `CheckoutLatencyDemo` fires. p95 on the dashboard crosses the 400ms line. Use `"mode":"both"` when you want one screenshot of both SLOs burning.

### WAN cut

Get the GCP address on the Pi with `dig +short YOURNAME-metrics.duckdns.org`. Then:

```bash
GCP_IP=$(dig +short YOURNAME-metrics.duckdns.org | head -n1)
sudo iptables -I OUTPUT -p tcp -d "$GCP_IP" --dport 443 -j REJECT
```

Keep the SSH session. This rule does not block SSH. For 15 to 20 minutes:

- Grafana's checkout series stops moving, then goes stale.
- `EdgeTelemetryMissing` is pending and then firing.
- On the Pi, `prometheus_remote_storage_samples_pending` climbs. Read it locally. It cannot be remote-written while the path is down.
- New checkouts still succeed. The telemetry path is not on the checkout request path.

Restore:

```bash
sudo iptables -D OUTPUT -p tcp -d "$GCP_IP" --dport 443 -j REJECT
```

Samples return with their original timestamps. A short cut should not leave a hole. If Prometheus logs `out of order` or `too old`, the WAL held data longer than the two-hour acceptance window; shorten the drill or raise `out_of_order_time_window` in `cloud/gcp/prometheus/prometheus.yml` and reload.

Repeat against the AWS IP if you want the log path in the same story. Log lines during a long cut can be dropped, because the log client does not have the stable disk WAL the metrics client has.

### Alert pipeline

Stop Alertmanager on the GCP VM with `docker compose stop alertmanager`. If `HEALTHCHECKS_URL` is set, the dead-man's switch misses its ping. Start it again with `docker compose start alertmanager`. `Watchdog` must still be absent from Discord.

## 5. Laptop Kubernetes check

After the live path works:

```bash
k3d cluster create edgesight --agents 0
kubectl create namespace edgesight
kubectl -n edgesight create configmap prometheus-config \
  --from-file=prometheus.yml=cloud/gcp/prometheus/prometheus.yml \
  --from-file=slo.yml=cloud/gcp/prometheus/rules/slo.yml
kubectl apply -f cloud/k3s/prometheus.yaml
kubectl -n edgesight rollout status deploy/prometheus
```

This proves the rules load under Kubernetes. It does not replace the GCP receiver.

## 6. Backup and restore

Dashboards and rules are in git. Prometheus and Loki are not. Stop the process, archive the volume, then start it again. A copy taken while the process is running is refused, because a live TSDB tar does not restore cleanly.

On the GCP VM:

```bash
cd ~/EdgeSight/cloud/gcp
docker compose stop prometheus
sh ~/EdgeSight/scripts/backup-volume.sh edgesight-metrics_prometheus-data ~/edgesight-backups
docker compose start prometheus
```

On the AWS VM:

```bash
cd ~/EdgeSight/cloud/aws
docker compose stop loki
sh ~/EdgeSight/scripts/backup-volume.sh edgesight-observe_loki-data ~/edgesight-backups
docker compose start loki
```

Copy the `.tar.gz` off the VM. The disk you just backed up is the disk that can fail.

Restore, after stopping the same service:

```bash
docker compose stop prometheus
sh ~/EdgeSight/scripts/restore-volume.sh edgesight-metrics_prometheus-data ~/edgesight-backups/FILE.tar.gz
docker compose start prometheus
```

Then query `up`. The series from before the backup should be there. `sh scripts/test-backup-restore.sh` on a laptop does the same round trip against a throwaway volume.

## Troubleshooting

| What you see | What it usually means |
| --- | --- |
| Caddy logs `timeout` or `connection refused` during ACME | DNS does not point at this VM yet, or port 80 is closed. `dig` from your laptop, then the firewall |
| Let's Encrypt rate limit | You deleted the `caddy-data` volume and retried too often. Keep that volume |
| Remote write returns 401 | Ingest password on the Pi and in `cloud/gcp/.env` differ. Restart the GCP Caddy after changing `.env` |
| Remote write or log push returns 429 | The source IP crossed 300 requests in one minute. Alloy retries. A sustained 429 from one Pi means something other than the collector is posting |
| Remote write returns 400 with an empty test body | Working. Send real traffic from the Pi |
| `exec format error` on the Pi or on `t4g.micro` | The image is the wrong architecture, or the Pi OS is 32-bit. Re-pull on the device. Do not `docker save` an image from an Intel laptop onto the Pi |
| Alloy exits on `sys.env` | A variable in `edge/.env` is missing. `docker compose logs alloy` prints the name |
| No Loki lines | Checkout must be writing `/var/log/edgesight/checkout.log`. `prepare-logs` has to finish before checkout starts, and Alloy mounts that volume read-only |
| Series exist and then vanish after a cut | They were older than `out_of_order_time_window`. Also check `timedatectl` on both ends |
| Grafana panel says `No data` for 30d on a new install | `increase(...[30d])` is empty until samples exist. Use the 5-minute error-ratio panel first |
| 30-day availability looks perfect after a crash | Counters reset when checkout restarts. Check `checkout_process_start_timestamp_seconds`. The burn alerts use the 5-minute and 1-hour windows, which refill quickly |
| `CheckoutAvailabilityFastBurn` never fires in a 10-minute demo | It is not supposed to. Show `CheckoutAvailabilityDemo`, then open `slo.yml` and explain the 1-hour window |
| Discord is noisy every hour | `Watchdog` or a demo alert is reaching the paging receiver. `severity="none"` and `demo="true"` each have their own route in the entrypoint. Check you did not replace the generated config by hand |
| GCP bill is not zero | Public IPv4, a non-standard disk, the wrong region, or egress over 1 GB. Billing, Reports, group by SKU |
| AWS credits fall faster than expected | A NAT gateway or a second volume. Delete anything that is not this one instance |
| Prometheus is OOM-killed | `docker stats`. `prometheus_tsdb_head_series` will be high. Do not raise the limit first; find the label. The keep-list in `edge/alloy/config.alloy` is the control |
| Loki permission denied on `/loki` | `docker compose down` and `docker volume rm edgesight-observe_loki-data`, then up again. The named volume should be created by the image's user. If it still fails, `sudo chown -R 10001:10001` on a bind mount you add yourself |
| Pi clock is wrong after a long power cut | NTP was not synced before Alloy started. `timedatectl status`, then `docker compose restart alloy` |
| SD card fills | WAL plus container json logs. `docker system df`. The compose files cap json logs. A USB SSD is the durable fix; the 4-hour WAL is the wrong thing to put on a worn SD card if you have another disk |
