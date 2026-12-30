#!/usr/bin/env bash
# Create the schema on staging RDS and seed the lessons when the database is empty.
# RDS has no public address, so traffic goes through a temporary pod in the cluster.
#   bash deploy/scripts/staging-db.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
. deploy/scripts/staging-env.sh
LOCAL_PORT=${LOCAL_PORT:-15432}

if [ -z "${REMOTE_DATABASE_URL:-}" ]; then
  require_account
  REMOTE_DATABASE_URL=$(aws ssm get-parameter --name "/$CLUSTER/database-url" --with-decryption \
    --query Parameter.Value --output text | tr -d '\r')
fi
hostport=${REMOTE_DATABASE_URL#*@}; hostport=${hostport%%/*}
# Exported, so it wins over DATABASE_URL in .env (dotenv never overrides existing variables).
export DATABASE_URL="${REMOTE_DATABASE_URL%@*}@127.0.0.1:$LOCAL_PORT/${REMOTE_DATABASE_URL##*/}?sslmode=no-verify"

cleanup() {
  [ -n "${PF:-}" ] && kill "$PF" 2>/dev/null || true
  k -n default delete pod pg-tunnel --ignore-not-found --wait=false >/dev/null
}
trap cleanup EXIT
k -n default delete pod pg-tunnel --ignore-not-found >/dev/null
k -n default run pg-tunnel --image=alpine/socat:1.8.0.3 --restart=Never -- \
  tcp-listen:5432,fork,reuseaddr "tcp-connect:$hostport" >/dev/null
k -n default wait --for=condition=Ready pod/pg-tunnel --timeout=120s
# kubectl directly, not k(): $! must be the process that cleanup kills.
kubectl --context "$KUBE_CONTEXT" -n default port-forward pod/pg-tunnel "$LOCAL_PORT:5432" >/dev/null 2>&1 &
PF=$!
sleep 4

bash deploy/scripts/db-init.sh
