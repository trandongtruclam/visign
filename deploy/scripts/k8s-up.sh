#!/usr/bin/env bash
# Local Kubernetes environment with kind (no cloud account needed).
#   bash deploy/scripts/k8s-up.sh            # cluster + metrics-server + app (dev) + monitoring
# Requires: docker, kind, kubectl. Images visign-model:local (and optionally visign-web:local) built beforehand.
set -euo pipefail
cd "$(dirname "$0")/../.."
CLUSTER=${CLUSTER:-visign}
NS=${NS:-visign-dev}

if ! kind get clusters | grep -qx "$CLUSTER"; then
  kind create cluster --name "$CLUSTER" --config deploy/k8s/kind-config.yaml
fi
kubectl config use-context "kind-$CLUSTER"

# metrics-server is required by the HPA (kind kubelets use self-signed certs)
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml
kubectl -n kube-system patch deployment metrics-server --type=json \
  -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]' || true

for img in visign-model:local visign-web:local; do
  if docker image inspect "$img" >/dev/null 2>&1; then kind load docker-image "$img" --name "$CLUSTER"; fi
done

kubectl apply -k deploy/k8s/overlays/dev
if [ -f .env ]; then
  kubectl -n "$NS" create secret generic web-secrets --from-env-file=.env --dry-run=client -o yaml | kubectl apply -f -
fi
docker image inspect visign-web:local >/dev/null 2>&1 || kubectl -n "$NS" scale deploy/web --replicas=0

KUBE_CONTEXT="kind-$CLUSTER" bash deploy/scripts/monitoring-up.sh

kubectl -n "$NS" rollout status deploy/model-api --timeout=300s
echo
echo "Ready. Port-forward:"
echo "  kubectl -n $NS port-forward svc/model-api 8080:8000"
echo "  kubectl -n monitoring port-forward svc/grafana 3001:3000"
echo "  kubectl -n monitoring port-forward svc/prometheus 9090:9090"
