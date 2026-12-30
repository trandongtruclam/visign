#!/usr/bin/env bash
# Run benchmark/loadtest.py from inside the cluster, so the Service spreads requests over all pods.
# (A port-forward always hits one pod and would hide the effect of the HPA.)
#   bash deploy/scripts/loadtest-k8s.sh single 1        # one replica, no scaling
#   bash deploy/scripts/loadtest-k8s.sh hpa 6           # HPA from 1 to 6 replicas
# Extra arguments go to loadtest.py, for example: --levels 1 5 10 --duration 60 --repeats 3
set -euo pipefail
cd "$(dirname "$0")/../.."
. deploy/scripts/staging-env.sh
NS=${NS:-visign}
TARGET=${1:?target name}; MAX=${2:?max replicas}; shift 2
[ $# -gt 0 ] || set -- --levels 1 5 10 25 --duration 60 --repeats 3
n() { k -n "$NS" "$@"; }

original_max=$(n get hpa model-api -o jsonpath='{.spec.maxReplicas}')
cleanup() {
  n patch hpa model-api --type merge -p "{\"spec\":{\"maxReplicas\":$original_max}}" >/dev/null || true
  n delete pod loadtest --ignore-not-found --wait=false >/dev/null || true
  n delete configmap loadtest --ignore-not-found >/dev/null || true
}
trap cleanup EXIT

n patch hpa model-api --type merge -p "{\"spec\":{\"maxReplicas\":$MAX}}"
n scale deployment/model-api --replicas=1
n rollout status deployment/model-api --timeout=180s

n delete pod loadtest --ignore-not-found >/dev/null
n create configmap loadtest --from-file=benchmark/loadtest.py --dry-run=client -o yaml | n apply -f -
n apply -f - <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: loadtest
  labels: {app: loadtest}
spec:
  restartPolicy: Never
  containers:
    - name: loadtest
      image: python:3.11-slim
      command: ["sh", "-c", "mkdir -p /work && cp /src/loadtest.py /work/ && pip install -q httpx numpy && touch /work/ready && sleep infinity"]
      readinessProbe: {exec: {command: ["test", "-f", "/work/ready"]}}
      resources: {requests: {cpu: 250m, memory: 256Mi}}
      volumeMounts: [{name: src, mountPath: /src}]
  volumes:
    - {name: src, configMap: {name: loadtest}}
EOF
n wait --for=condition=Ready pod/loadtest --timeout=180s
n exec loadtest -- python /work/loadtest.py --url http://model-api:8000 --target "$TARGET" "$@"
mkdir -p benchmark/results
n cp loadtest:/work/results benchmark/results
echo "results are in benchmark/results/$TARGET-*"
