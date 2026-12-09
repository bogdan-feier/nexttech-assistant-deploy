CLUSTER := nexttech
APP_VERSION := $(shell awk '/^appVersion:/ {gsub(/"/, "", $$2); print $$2}' nexttech-assistant/Chart.yaml)
IMAGES := nexttech-assistant-svc:${APP_VERSION} nexttech-assistant-ui:${APP_VERSION}

-include .env
export

.PHONY: up down cluster platform infra images app diff

up: cluster platform infra images app

cluster:
	kind get clusters | grep -qx $(CLUSTER) || kind create cluster --name $(CLUSTER) --config kind-config.yaml
	kubectl config use-context kind-$(CLUSTER)

platform:
	helmfile apply --selector tier=platform

infra:
	@test -n "$$DB_PASSWORD" || (echo "DB_PASSWORD is empty: cp .env.example .env and fill it in" && exit 1)
	kubectl create secret generic assistant-db-app --type=kubernetes.io/basic-auth \
		--from-literal=username=assistant --from-literal=password="$$DB_PASSWORD" \
		--dry-run=client -o yaml | kubectl apply -f -
	kubectl apply -f infra/
	kubectl wait --for=condition=Ready clusters.postgresql.cnpg.io/assistant-db --timeout=10m

images:
	kind load docker-image $(IMAGES) --name $(CLUSTER)

app:
	helmfile apply --selector tier=app

diff:
	helmfile diff

down:
	kind delete cluster --name $(CLUSTER)