CLUSTER := nexttech
APP_VERSION := $(shell awk '/^appVersion:/ {gsub(/"/, "", $$2); print $$2}' nexttech-assistant/Chart.yaml)
IMAGES := nexttech-assistant-svc:${APP_VERSION} nexttech-assistant-ui:${APP_VERSION}

COLLECTION := $(shell awk '$$1 == "VECTOR_STORE__COLLECTION_NAME:" {print $$2}' nexttech-assistant/values.yaml)
VECTOR_SIZE := $(shell awk '$$1 == "EMBEDDINGS__SIZE:" {gsub(/"/, "", $$2); print $$2}' nexttech-assistant/values.yaml)
VECTOR_DISTANCE := $(shell awk '$$1 == "EMBEDDINGS__DISTANCE:" {print $$2}' nexttech-assistant/values.yaml)

-include .env
export

.PHONY: up down cluster platform observability infra collection images secrets gitops diff ports

up: cluster platform observability infra collection images secrets gitops

cluster:
	kind get clusters | grep -qx $(CLUSTER) || kind create cluster --name $(CLUSTER) --config kind-config.yaml
	kubectl config use-context kind-$(CLUSTER)

platform:
	helmfile apply --selector tier=platform

observability:
	@test -n "$$SLACK_WEBHOOK_URL" || (echo "SLACK_WEBHOOK_URL is empty: add it to .env" && exit 1)
	kubectl create namespace monitoring --dry-run=client -o yaml | kubectl apply -f -
	kubectl -n monitoring create secret generic alertmanager-slack \
		--from-literal=webhook-url="$$SLACK_WEBHOOK_URL" \
		--dry-run=client -o yaml | kubectl apply -f -
	helmfile apply --selector tier=observability

infra:
	@test -n "$$DB_PASSWORD" || (echo "DB_PASSWORD is empty: cp .env.example .env and fill it in" && exit 1)
	kubectl create secret generic assistant-db-app --type=kubernetes.io/basic-auth \
		--from-literal=username=assistant --from-literal=password="$$DB_PASSWORD" \
		--dry-run=client -o yaml | kubectl apply -f -
	kubectl apply -f infra/
	kubectl wait --for=condition=Ready clusters.postgresql.cnpg.io/assistant-db --timeout=10m

collection:
	@kubectl port-forward svc/qdrant 16333:6333 >/dev/null & pf=$$!; trap 'kill $$pf' EXIT; \
	for i in $$(seq 30); do curl -s -o /dev/null localhost:16333 && break; sleep 1; done; \
	if curl -sf -o /dev/null localhost:16333/collections/$(COLLECTION); then \
		echo "Qdrant collection $(COLLECTION) already exists"; \
	else \
		curl -sf -o /dev/null -X PUT localhost:16333/collections/$(COLLECTION) -H 'Content-Type: application/json' \
			-d '{"vectors": {"size": $(VECTOR_SIZE), "distance": "$(VECTOR_DISTANCE)"}}' \
		&& echo "Created Qdrant collection $(COLLECTION)"; \
	fi

images:
	kind load docker-image $(IMAGES) --name $(CLUSTER)

secrets:
	@test -n "$$DB_PASSWORD" || (echo "DB_PASSWORD is empty: cp .env.example .env and fill it in" && exit 1)
	kubectl create secret generic assistant-nexttech-assistant-api-secret \
		--from-literal=DATABASE__URL="postgresql+asyncpg://assistant:$$DB_PASSWORD@assistant-db-rw:5432/assistant" \
		--from-literal=DATABASE__PASSWORD="$$DB_PASSWORD" \
		--from-literal=JWT__SECRET_KEY="$$JWT_SECRET_KEY" \
		--from-literal=SSO__CLIENT_SECRET="$$SSO_CLIENT_SECRET" \
		--from-literal=TICKET_AGENT__TICKETING_SERVICE_API_KEY="$${TICKETING_API_KEY:-placeholder}" \
		--from-literal=SMTP__PASSWORD="$$SMTP_PASSWORD" \
		--dry-run=client -o yaml | kubectl apply -f -
	kubectl create secret generic assistant-nexttech-assistant-migrate \
		--from-literal=DATABASE__URL="postgresql+asyncpg://assistant:$$DB_PASSWORD@assistant-db-rw:5432/assistant" \
		--from-literal=INITIAL_ADMIN_EMAIL="$$ADMIN_EMAIL" \
		--from-literal=INITIAL_ADMIN_FULL_NAME="$$ADMIN_FULL_NAME" \
		--from-literal=INITIAL_ADMIN_PASSWORD="$$ADMIN_PASSWORD" \
		--dry-run=client -o yaml | kubectl apply -f -

gitops:
	helmfile apply --selector tier=gitops
	kubectl apply -f argocd/

diff:
	helmfile diff

down:
	kind delete cluster --name $(CLUSTER)

ports:
	@scripts/ports.sh