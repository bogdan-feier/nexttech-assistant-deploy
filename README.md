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

## After a restart

If Docker was stopped (for example, after a reboot), start it and the cluster again:

```bash
colima start                           # Colima only; Docker Desktop starts by itself
docker start nexttech-control-plane
```

## Stop

`make down` deletes the cluster and all its data.
