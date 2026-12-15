#!/usr/bin/env bash
set -u

# name|namespace|service|local port:service port
UIS=(
  "Grafana|monitoring|monitoring-grafana|3000:80"
  "Argo CD|argocd|argocd-server|8080:80"
  "Prometheus|monitoring|monitoring-kube-prometheus-prometheus|9090:9090"
  "Alertmanager|monitoring|monitoring-kube-prometheus-alertmanager|9093:9093"
)

for ui in "${UIS[@]}"; do
  IFS='|' read -r name _ _ ports <<<"$ui"
  if lsof -nP -iTCP:"${ports%%:*}" -sTCP:LISTEN >/dev/null 2>&1; then
    echo "Port ${ports%%:*} for $name is already in use: stop what holds it (lsof -iTCP:${ports%%:*}) and try again." >&2
    exit 1
  fi
done

trap 'trap - INT TERM HUP; kill 0' INT TERM HUP

forward() {
  while true; do
    kubectl -n "$1" port-forward "svc/$2" "$3" >/dev/null 2>&1
    sleep 2
  done
}

for ui in "${UIS[@]}"; do
  IFS='|' read -r name namespace service ports <<<"$ui"
  forward "$namespace" "$service" "$ports" &
  printf '%-13s http://localhost:%s\n' "$name" "${ports%%:*}"
done
echo "Assistant     http://localhost"
echo "Press Ctrl+C to stop."
wait