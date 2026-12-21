SHELL := /bin/bash -o pipefail
CLUSTER := nexttech
SEALED_SECRETS_KEY := $(HOME)/.nexttech/sealed-secrets-key.yaml
SEAL := kubeseal --format yaml | sed '/creationTimestamp: null/d'
APP_VERSION := $(shell awk '/^appVersion:/ {gsub(/"/, "", $$2); print $$2}' nexttech-assistant/Chart.yaml)
IMAGES := nexttech-assistant-svc:${APP_VERSION} nexttech-assistant-ui:${APP_VERSION}

COLLECTION := $(shell awk '$$1 == "VECTOR_STORE__COLLECTION_NAME:" {print $$2}' nexttech-assistant/values.yaml)
VECTOR_SIZE := $(shell awk '$$1 == "EMBEDDINGS__SIZE:" {gsub(/"/, "", $$2); print $$2}' nexttech-assistant/values.yaml)
VECTOR_DISTANCE := $(shell awk '$$1 == "EMBEDDINGS__DISTANCE:" {print $$2}' nexttech-assistant/values.yaml)

-include .env
export

.PHONY: up down cluster platform gitops observability infra collection images app seal seal-key-backup diff ports loadtest backup

up: cluster platform gitops observability infra collection images app

cluster:
	kind get clusters | grep -qx $(CLUSTER) || kind create cluster --name $(CLUSTER) --config kind-config.yaml
	kubectl config use-context kind-$(CLUSTER)

platform:
	@if [ -f $(SEALED_SECRETS_KEY) ] && ! kubectl -n kube-system get secret -l sealedsecrets.bitnami.com/sealed-secrets-key -o name | grep -q .; then \
		kubectl apply -f $(SEALED_SECRETS_KEY); fi
	helmfile apply --selector tier=platform

observability:
	helmfile apply --selector tier=observability

infra:
	kubectl apply -f infra/
	kubectl wait --for=condition=Ready clusters.postgresql.cnpg.io/assistant-db --timeout=10m
	kubectl apply -f infra/backups/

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

gitops:
	kubectl create namespace monitoring --dry-run=client -o yaml | kubectl apply -f -
	helmfile apply --selector tier=gitops
	kubectl apply -f argocd/secrets.yaml
	for s in assistant-db-app assistant-nexttech-assistant-api-secret assistant-nexttech-assistant-migrate assistant-db-backup-s3; do \
		kubectl -n default wait --for=create --timeout=5m secret/$$s || exit 1; done
	for s in alertmanager-slack grafana-admin; do \
		kubectl -n monitoring wait --for=create --timeout=5m secret/$$s || exit 1; done

app:
	kubectl apply -f argocd/assistant.yaml

seal:
	@test -n "$$DB_PASSWORD" || (echo "DB_PASSWORD is empty: cp .env.example .env and fill it in" && exit 1)
	@test -n "$$SLACK_WEBHOOK_URL" || (echo "SLACK_WEBHOOK_URL is empty: add it to .env" && exit 1)
	@test -n "$$BACKUP_ACCESS_KEY_ID" || (echo "BACKUP_ACCESS_KEY_ID is empty: add the backup user's AWS keys to .env" && exit 1)
	@mkdir -p secrets
	kubectl -n default create secret generic assistant-nexttech-assistant-api-secret \
		--from-literal=DATABASE__URL="postgresql+asyncpg://assistant:$$DB_PASSWORD@assistant-db-rw:5432/assistant" \
		--from-literal=DATABASE__PASSWORD="$$DB_PASSWORD" \
		--from-literal=JWT__SECRET_KEY="$$JWT_SECRET_KEY" \
		--from-literal=SSO__CLIENT_SECRET="$$SSO_CLIENT_SECRET" \
		--from-literal=TICKET_AGENT__TICKETING_SERVICE_API_KEY="$${TICKETING_API_KEY:-placeholder}" \
		--from-literal=SMTP__PASSWORD="$$SMTP_PASSWORD" \
		--dry-run=client -o yaml | $(SEAL) > secrets/api.yaml
	kubectl -n default create secret generic assistant-nexttech-assistant-migrate \
		--from-literal=DATABASE__URL="postgresql+asyncpg://assistant:$$DB_PASSWORD@assistant-db-rw:5432/assistant" \
		--from-literal=INITIAL_ADMIN_EMAIL="$$ADMIN_EMAIL" \
		--from-literal=INITIAL_ADMIN_FULL_NAME="$$ADMIN_FULL_NAME" \
		--from-literal=INITIAL_ADMIN_PASSWORD="$$ADMIN_PASSWORD" \
		--dry-run=client -o yaml | $(SEAL) > secrets/migrate.yaml
	kubectl -n default create secret generic assistant-db-app --type=kubernetes.io/basic-auth \
		--from-literal=username=assistant --from-literal=password="$$DB_PASSWORD" \
		--dry-run=client -o yaml | $(SEAL) > secrets/db-app.yaml
	kubectl -n monitoring create secret generic alertmanager-slack \
		--from-literal=webhook-url="$$SLACK_WEBHOOK_URL" \
		--dry-run=client -o yaml | $(SEAL) > secrets/alertmanager-slack.yaml
	kubectl -n monitoring create secret generic grafana-admin \
		--from-literal=admin-user=admin --from-literal=admin-password="$$GRAFANA_ADMIN_PASSWORD" \
		--dry-run=client -o yaml | $(SEAL) > secrets/grafana-admin.yaml
	kubectl -n default create secret generic assistant-db-backup-s3 \
		--from-literal=ACCESS_KEY_ID="$$BACKUP_ACCESS_KEY_ID" \
		--from-literal=ACCESS_SECRET_KEY="$$BACKUP_SECRET_ACCESS_KEY" \
		--from-literal=REGION="$$BACKUP_REGION" \
		--dry-run=client -o yaml | $(SEAL) > secrets/db-backup-s3.yaml
	@$(MAKE) --no-print-directory seal-key-backup

seal-key-backup:
	@kubectl -n kube-system get secret -l sealedsecrets.bitnami.com/sealed-secrets-key -o name | grep -q . \
		|| (echo "No sealing keys found: is the sealed-secrets controller running?" && exit 1)
	@mkdir -p $(dir $(SEALED_SECRETS_KEY))
	kubectl -n kube-system get secret -l sealedsecrets.bitnami.com/sealed-secrets-key -o yaml > $(SEALED_SECRETS_KEY)
	@chmod 600 $(SEALED_SECRETS_KEY)
	@echo "Sealing keys saved to $(SEALED_SECRETS_KEY): keep this file out of Git"

diff:
	helmfile diff

down:
	kind delete cluster --name $(CLUSTER)

ports:
	@scripts/ports.sh

backup:
	@scripts/backup.sh

K6_ARGS ?= --iterations 1
loadtest:
	@scripts/loadtest.sh $(K6_ARGS)
