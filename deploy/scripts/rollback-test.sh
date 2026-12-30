#!/usr/bin/env bash
# Experiment: a bad release (model cannot load) must NOT interrupt the serving version,
# and rollback time is measured.
#   bash deploy/scripts/rollback-test.sh   (run benchmark/loadtest.py in parallel to count failed requests)
set -euo pipefail
NS=${NS:-visign-dev}
DEP=deploy/model-api
OUT=benchmark/results/rollback-$(date +%Y%m%d-%H%M%S).log
mkdir -p benchmark/results
log() { echo "$(date +%s.%N | cut -c1-14) $*" | tee -a "$OUT"; }

log "current revision: $(kubectl -n $NS rollout history $DEP | tail -2 | head -1)"
log "deploying BAD release (MODEL_DIR points to nothing)"
T0=$(date +%s)
kubectl -n $NS set env $DEP MODEL_DIR=/nonexistent LEGACY_CHECKPOINT=/nonexistent >/dev/null

# New pod never becomes Ready -> readiness gate keeps old pods serving (maxUnavailable=0).
if kubectl -n $NS rollout status $DEP --timeout=60s; then
  log "UNEXPECTED: bad release became ready"; exit 1
fi
T1=$(date +%s)
log "bad release detected as not-ready after $((T1 - T0))s; ready pods still serving: $(kubectl -n $NS get $DEP -o jsonpath='{.status.readyReplicas}')"

kubectl -n $NS rollout undo $DEP >/dev/null
kubectl -n $NS rollout status $DEP --timeout=180s
T2=$(date +%s)
log "rollback completed in $((T2 - T1))s (detect->stable); total incident $((T2 - T0))s"
log "served model: $(kubectl -n $NS exec $DEP -- python -c "import urllib.request;print(urllib.request.urlopen('http://localhost:8000/readyz').read().decode())")"
