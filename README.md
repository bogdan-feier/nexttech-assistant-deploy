# nexttech-assistant-deploy

Runs the NextTech Assistant on a local kind cluster.

## Prerequisites

- Docker, kind, kubectl, helm, helmfile (`helmfile init` once)
- Ollama on the host with `qwen3:8b` pulled
- The app images built locally: `nexttech-assistant-svc:0.1.0`, `nexttech-assistant-ui:0.1.0`

## Start

```bash
cp .env.example .env   # fill it in
make up
```

Open http://localhost. Mailpit's inbox: `kubectl port-forward svc/mailpit-http 8025:80`, then http://localhost:8025.

## Stop

`make down` deletes the cluster and all its data.