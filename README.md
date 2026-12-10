# nexttech-assistant-deploy

Runs the NextTech Assistant on a local kind cluster.

## Prerequisites

- Docker (Docker Desktop or Colima), kind v0.33.0, kubectl, helm, helmfile (`helmfile init` once)
- Ollama on the host with `qwen3:8b` pulled; the app reaches it at `host.docker.internal:11434`
- The app images built locally, tagged with `appVersion` from `nexttech-assistant/Chart.yaml`: `nexttech-assistant-svc`, `nexttech-assistant-ui`

## Start

```bash
cp .env.example .env   # fill it in
make up
```

On a new cluster the API's first start downloads its AI models, so `make up` can take 15–20 minutes. Later starts reuse them.

Open http://localhost. Mailpit's inbox: `kubectl port-forward svc/mailpit-http 8025:80`, then http://localhost:8025.

`make diff` shows what `make up` would change.

## Monitoring

`make up` also installs Prometheus and Grafana (kube-prometheus-stack), Loki and Alloy in the `monitoring` namespace, which adds about 1.2 GB of memory. `make observability` installs or updates only them.

- Grafana: `kubectl -n monitoring port-forward svc/monitoring-grafana 3000:80`, then http://localhost:3000, user `admin`, password `GRAFANA_ADMIN_PASSWORD` from `.env`. The CloudNativePG and Envoy / Overview dashboards cover the database and the gateway.
- Prometheus: `kubectl -n monitoring port-forward svc/monitoring-kube-prometheus-prometheus 9090:9090`, then http://localhost:9090. Status → Targets shows what it scrapes.
- Logs: in Grafana, Explore → Loki. Alloy sends every pod's output to Loki, labelled by `namespace`, `pod`, `container` and `app`, and Loki keeps it for 3 days, so logs outlive restarted pods. For example, `{container="api"} |= "ERROR"`.

What Prometheus scrapes is in `infra/monitoring.yaml`; what Alloy collects is its config in `helmfile.yaml.gotmpl`. A new target in a namespace with network policies also needs a rule in `infra/network-policies.yaml` that lets the `monitoring` namespace in.

## After a restart

If Docker was stopped (for example, after a reboot), start it and the cluster again:

```bash
colima start                           # Colima only; Docker Desktop starts by itself
docker start nexttech-control-plane
```

## Stop

`make down` deletes the cluster and all its data.
