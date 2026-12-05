# nexttech-assistant-deploy

Runs the NextTech Company Assistant on a local Kubernetes cluster (kind), with Helm.

```
.
├── kind-config.yaml          # the kind cluster: one node, ports 80 and 443 open on the host
├── infra/
│   ├── postgres.yaml         # the Postgres cluster (CloudNativePG)
│   └── gateway.yaml          # the entry point on http://localhost (Envoy Gateway)
└── nexttech-assistant/       # the app's Helm chart
    ├── values.yaml           # settings that are not secret
    └── templates/
        ├── api-*.yaml        # the backend: Deployment, Service, ConfigMap, Secret, volumes
        ├── migrate-*.yaml    # the database migration, run before every install and upgrade
        ├── ui-*.yaml         # the web client: nginx serving the built files
        └── httproute.yaml    # /api/v1 → API, everything else → UI
```

Secrets are not in git. They go in `values-kind-secrets.yaml`, next to this README (see step 6).

## How it fits together

```
browser → http://localhost → Envoy Gateway → /api/v1 → API pod → Postgres, Qdrant, Ollama (on the Mac)
                                           → /       → UI pod (nginx)
```

The UI and the API share one origin, so the auth cookies and the CSRF check work as they do in development.

## Prerequisites

- Docker. With Colima, give it enough room for the API (it loads the embedding and parsing models):

  ```bash
  colima start --cpu 6 --memory 14
  ```

- `kind`, `kubectl` and `helm`:

  ```bash
  brew install kind kubectl helm
  ```

- The two app repos cloned next to this one: `~/nexttech-assistant-svc` and `~/nexttech-assistant-ui`.
- Ollama on the Mac, listening on every interface so the cluster can reach it, with the model in `values.yaml` (`LLM__MODEL_NAME`):

  ```bash
  ollama pull qwen3:8b
  OLLAMA_HOST=0.0.0.0 ollama serve
  ```

## Setup

Run every command from this folder.

### 1. Create the cluster

```bash
kind create cluster --name nexttech --config kind-config.yaml
```

### 2. Postgres

Install the CloudNativePG operator:

```bash
helm repo add cnpg https://cloudnative-pg.github.io/charts && helm repo update
helm install cnpg cnpg/cloudnative-pg --namespace cnpg-system --create-namespace --wait
```

Create the database user's secret, with a password you generate:

```bash
kubectl create secret generic assistant-db-app --type=kubernetes.io/basic-auth \
  --from-literal=username=assistant --from-literal=password=<database password>
```

Create the Postgres cluster and wait until it is ready:

```bash
kubectl apply -f infra/postgres.yaml
kubectl wait --for=condition=Ready cluster/assistant-db --timeout=5m
```

The app reaches it at `assistant-db-rw:5432`.

### 3. Qdrant

```bash
helm repo add qdrant https://qdrant.github.io/qdrant-helm && helm repo update
helm install qdrant qdrant/qdrant --set image.tag=v1.19.0 --wait
```

The version matches the one in the backend's `docker-compose.yml`. The app reaches it at `http://qdrant:6333`.

### 4. Envoy Gateway

```bash
helm install eg oci://docker.io/envoyproxy/gateway-helm --version v1.10.0 -n envoy-gateway-system --create-namespace
kubectl wait --timeout=5m -n envoy-gateway-system deployment/envoy-gateway --for=condition=Available
kubectl apply -f infra/gateway.yaml
```

kind has no load balancer, so `infra/gateway.yaml` gives the Envoy pod port 80 of the kind node directly (`hostPort`). `kind-config.yaml` maps that port to port 80 on the Mac.

### 5. Build the images and load them into kind

```bash
docker build -t nexttech-assistant-svc:0.1.0 ~/nexttech-assistant-svc
docker build -t nexttech-assistant-ui:0.1.0 ~/nexttech-assistant-ui
kind load docker-image nexttech-assistant-svc:0.1.0 --name nexttech
kind load docker-image nexttech-assistant-ui:0.1.0 --name nexttech
```

The chart uses `imagePullPolicy: IfNotPresent`, so the cluster uses the loaded images and never pulls them from a registry.

### 6. Write the secrets file

Create `values-kind-secrets.yaml` next to this README. Git ignores it.

```yaml
api:
  secrets:
    DATABASE__PASSWORD: "<database password from step 2>"
    DATABASE__URL: "postgresql+asyncpg://assistant:<database password>@assistant-db-rw:5432/assistant"
    JWT__SECRET_KEY: "<random string, e.g. openssl rand -hex 32>"
    SSO__CLIENT_SECRET: "<the Entra app's client secret>"
    SMTP__PASSWORD: ""
    TICKET_AGENT__TICKETING_SERVICE_API_KEY: "<ticketing API key, or any placeholder>"

migration:
  secrets:
    INITIAL_ADMIN_EMAIL: "<your Microsoft sign-in email>"
    INITIAL_ADMIN_FULL_NAME: "<your name>"
    INITIAL_ADMIN_PASSWORD: "<random string>"
```

`INITIAL_ADMIN_EMAIL` must be the exact email you sign in to Microsoft with. Microsoft sign-in only accepts users that already exist, and on a new database that is only this admin.

```bash
chmod 600 values-kind-secrets.yaml
```

### 7. Install the app

```bash
helm install assistant nexttech-assistant -f values-kind-secrets.yaml --timeout 30m --wait
```

First the migration Job runs. Then the API starts. The first start downloads about 4 GB of models into the `assistant-models` volume and can take 15 minutes. Later starts reuse the volume.

```bash
kubectl get pods -w
```

### 8. Open it

```bash
curl http://localhost/api/v1/health
```

Then open http://localhost and sign in with Microsoft.

The Entra app registration must list `http://localhost/auth/sso/oauth2/code/` under Authentication → Redirect URIs.

## Deploying a change

The images are tagged with the chart's `appVersion` (in `Chart.yaml`). To release a new version of both, raise `appVersion`, build and load both images with that tag, then upgrade. To change only one image, set its own tag in `values.yaml` instead (`api.image.tag` or `ui.image.tag`), which overrides `appVersion`.

```bash
helm upgrade assistant nexttech-assistant -f values-kind-secrets.yaml --timeout 30m --wait
```

Use a new tag every time: with the same tag, the cluster keeps running the old image.

Pass `-f values-kind-secrets.yaml` on every upgrade, or the migration fails because its secrets are missing.

Check a template before deploying:

```bash
helm lint nexttech-assistant -f values-kind-secrets.yaml
helm template assistant nexttech-assistant -f values-kind-secrets.yaml --show-only templates/ui-deployment.yaml
```

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `kubernetes cluster unreachable ... connection refused` | Colima stopped, for example after a restart | `colima start --cpu 6 --memory 14`, wait about 30 seconds. To start it at login: `brew services start colima` |
| The API pod stays `0/1` for minutes after the first install | It is downloading the models | Wait. `kubectl logs deploy/assistant-nexttech-assistant-api -f` shows the progress |
| Microsoft sign-in returns to the app, then fails with 401 | No user in the database has your Microsoft email | Fix `INITIAL_ADMIN_EMAIL`. On an existing database, update the user's email in the `users` table |
| Chat answers fail or stay empty | The cluster cannot reach Ollama | Start Ollama with `OLLAMA_HOST=0.0.0.0` |
| `kubectl describe httproute assistant-nexttech-assistant` shows `Accepted: False` or `ResolvedRefs: False` | Wrong Gateway name, or a Service name or port that does not exist | The condition's message names the problem |

## Removing everything

```bash
kind delete cluster --name nexttech
```

This deletes the database, the documents and the downloaded models too.
