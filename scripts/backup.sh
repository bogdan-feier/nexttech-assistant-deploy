#!/usr/bin/env bash
set -euo pipefail

kubectl delete backup/assistant-db-manual job/assistant-files-backup-manual --ignore-not-found

kubectl apply -f - <<'EOF'
apiVersion: postgresql.cnpg.io/v1
kind: Backup
metadata:
  name: assistant-db-manual
spec:
  cluster:
    name: assistant-db
  method: plugin
  pluginConfiguration:
    name: barman-cloud.cloudnative-pg.io
EOF
kubectl create job assistant-files-backup-manual --from=cronjob/assistant-files-backup

kubectl wait backup/assistant-db-manual --for=jsonpath='{.status.phase}'=completed --timeout=10m
kubectl wait job/assistant-files-backup-manual --for=condition=complete --timeout=10m
