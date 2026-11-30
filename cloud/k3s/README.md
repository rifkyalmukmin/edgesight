# Kubernetes shape of the metrics tier

These manifests are the production-ready packaging of the same Prometheus that `cloud/gcp/docker-compose.yml` runs. They are applied to a local k3d or k3s cluster on a machine with at least 2 GB free, usually your laptop.

Do not apply them to the GCP e2-micro or the AWS t4g.micro. k3s itself wants several hundred megabytes, and those VMs are already budgeted for Prometheus or for Loki plus Grafana.

```bash
k3d cluster create edgesight --agents 0
kubectl create namespace edgesight
kubectl -n edgesight create configmap prometheus-config \
  --from-file=prometheus.yml=cloud/gcp/prometheus/prometheus.yml \
  --from-file=slo.yml=cloud/gcp/prometheus/rules/slo.yml
kubectl apply -f cloud/k3s/prometheus.yaml
kubectl -n edgesight port-forward svc/prometheus 9090:9090
```

Remote write from the Pi stays pointed at the always-on GCP endpoint. This cluster is evidence that the same rules run under Kubernetes. It is not a second production Prometheus unless you later have a larger node and you intentionally cut the GCP receiver over.

Prometheus will log that `alertmanager:9093` is down. That target exists in the GCP Compose network. On this laptop cluster the rules still load and evaluate; notifications are not part of this manifest.
