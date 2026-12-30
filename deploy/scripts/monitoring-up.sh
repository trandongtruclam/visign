#!/usr/bin/env bash
# Prometheus, Alertmanager and Grafana from deploy/monitoring. Safe to run again after editing a rule.
#   KUBE_CONTEXT=visign-staging bash deploy/scripts/monitoring-up.sh
# Set DISCORD_WEBHOOK_URL once to have alerts sent to a Discord channel.
set -euo pipefail
cd "$(dirname "$0")/../.."
KUBE_CONTEXT=${KUBE_CONTEXT:-$(kubectl config current-context)}
k() { kubectl --context "$KUBE_CONTEXT" -n monitoring "$@"; }
M=deploy/monitoring

k apply -f deploy/k8s/monitoring/monitoring.yaml
configmap() { k create configmap "$@" --dry-run=client -o yaml | k apply -f -; }
configmap prometheus-config --from-file=prometheus.yml=$M/prometheus-k8s.yml --from-file=alert-rules.yml=$M/alert-rules.yml
configmap alertmanager-config --from-file=alertmanager.yml=$M/alertmanager.yml
configmap grafana-datasources --from-file=$M/grafana/provisioning/datasources
configmap grafana-dashboard-provider --from-file=$M/grafana/provisioning/dashboards
configmap grafana-dashboards --from-file=$M/grafana/dashboards

if [ -n "${DISCORD_WEBHOOK_URL:-}" ]; then
  k create secret generic alertmanager-discord --from-literal=url="$DISCORD_WEBHOOK_URL" --dry-run=client -o yaml | k apply -f -
fi

k rollout restart deploy/prometheus deploy/alertmanager deploy/grafana
for d in prometheus alertmanager grafana; do k rollout status deploy/$d --timeout=180s; done
