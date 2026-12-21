# nexttech-assistant-deploy

Runs the NextTech Assistant on a local kind cluster.

## Prerequisites

- Docker (Docker Desktop or Colima), kind v0.33.0, kubectl, helm, helmfile (`helmfile init` once), kubeseal
- Ollama on the host with `qwen3:8b` pulled; the app reaches it at `host.docker.internal:11434`
- The app images built locally, tagged with `appVersion` from `nexttech-assistant/Chart.yaml`: `nexttech-assistant-svc`, `nexttech-assistant-ui`
- The sealing key in `~/.nexttech/sealed-secrets-key.yaml` (see Secrets)

## Start

```bash
make up
```

On a new cluster the API's first start downloads its AI models, so `make up` can take 15–20 minutes. Later starts reuse them.

helmfile installs the platform and monitoring charts. The app itself is deployed by Argo CD from the `nexttech-assistant/` chart on `main`, so a change to the chart goes live once it's merged.

Open http://localhost. `make ports` forwards Grafana, Argo CD, Prometheus and Alertmanager to localhost and prints their URLs. Argo CD's `admin` password: `kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d`. Mailpit's inbox: `kubectl port-forward svc/mailpit-http 8025:80`, then http://localhost:8025.

`make diff` shows what `make up` would change.

## Secrets

The secrets are in `secrets/` as SealedSecrets: encrypted, so they can be in Git. Argo CD applies them and the Sealed Secrets controller decrypts them with its key.

To change one, fill in `.env` (start from `.env.example`), run `make seal` and commit what changed in `secrets/`. `make seal` also saves the controller's key to `~/.nexttech/sealed-secrets-key.yaml`, and `make up` loads it into a new cluster. Never commit that file. Without it, nothing in `secrets/` can be decrypted and everything has to be sealed again from `.env`.

## Monitoring

`make up` also installs Prometheus, Alertmanager and Grafana (kube-prometheus-stack), Loki, Alloy and Tempo in the `monitoring` namespace. `make observability` installs or updates only them.

- Grafana: user `admin`, password `GRAFANA_ADMIN_PASSWORD` from `.env`. The CloudNativePG and Envoy / Overview dashboards cover the database and the gateway.
- Logs: Explore → Loki. Alloy sends every pod's output to Loki, labelled by `namespace`, `pod`, `container` and `app`. For example, `{container="api"} |= "ERROR"`.
- Traces: Explore → Tempo. API log lines carry a `trace_id` that opens the trace, and the Service Graph tab shows who calls what.
- Alerts: the rules are in `infra/alerts.yaml`, and Alertmanager sends them to Slack.

Prometheus, Loki and Tempo keep 3 days of data. None of it is backed up.

What Prometheus scrapes is in `infra/monitoring.yaml`; what Alloy collects is its config in `helmfile.yaml.gotmpl`. A new target in a namespace with network policies also needs a rule in `infra/network-policies.yaml` that lets the `monitoring` namespace in.

## Backups

Backups go to the S3 bucket `nexttech-assistant-7k3q` (eu-central-1), using the `BACKUP_*` keys from `.env`.

- Postgres: the Barman Cloud plugin archives the WAL as it's written and takes a full backup every night at 02:00 UTC. Backups are kept for 14 days.
- Documents and Qdrant: a CronJob copies the documents and a snapshot of each Qdrant collection to `files/` at 02:30 UTC. An S3 lifecycle rule deletes them after 14 days.

The schedules only count time while the Mac is awake, so on a laptop they can run days late. Alerts fire if a backup is more than 26 hours old or WAL archiving fails; `make backup` then takes both backups straight away.

To check that the latest files backup can be restored, without touching the live data:

```bash
kubectl apply -f drills/files-restore.yaml
kubectl logs -f assistant-files-restore-test
kubectl delete -f drills/files-restore.yaml
```

## Rebuild from backups

```bash
make down
make up
kubectl apply -f restore/files.yaml
```

`infra/postgres.yaml` creates the database from the backup, so `make up` restores Postgres by itself. `restore/files.yaml` puts back the documents and Qdrant. Run it right after `make up`, and don't rebuild between 01:00 and 03:30 UTC: at 02:00 the API deletes the records of documents missing from the folder, and at 02:30 the backup would save the empty folder.

Each rebuilt database has to archive to a new S3 folder. In `infra/postgres.yaml`, `externalClusters` names the folder to restore from and the plugin's `serverName` the folder to write to. Before the next rebuild, move both up by one: restore from `assistant-db-2`, write to `assistant-db-3`.

## Load test

```bash
make loadtest                                  # one user, one round
make loadtest K6_ARGS="--vus 3 --duration 10m"
```

`loadtest/chat.js` uses the app like an employee: it starts a conversation, asks a follow-up and lists the conversations. `scripts/loadtest.sh` adds a test employee to the database for the run, signs its login cookie with the API's JWT key and runs k6 in Docker; the employee and its conversations are deleted afterwards. The run fails if more than 1% of the checks fail or if 95% of the chat answers take longer than 60 seconds, the same limits as the alerts.

Every answer comes from Ollama, so it has to be running, and with more than a few users the test mostly shows how fast Ollama is. Watch Grafana while it runs.

## CI and updates

Every pull request runs `.github/workflows/validate.yaml`: yamllint, helm lint, kubeconform on everything that gets applied, kube-linter and a helmfile render. Renovate opens pull requests for new chart and image versions.

## After a restart

If Docker was stopped (for example, after a reboot), start it and the cluster again:

```bash
colima start                           # Colima only; Docker Desktop starts by itself
docker start nexttech-control-plane
```

## Stop

`make down` deletes the cluster. Postgres, the documents and Qdrant can be restored from S3; the monitoring data is gone.
