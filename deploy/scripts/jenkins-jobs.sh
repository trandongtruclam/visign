#!/usr/bin/env bash
# Create or update the Jenkins jobs, and optionally start a build.
# Jenkins keeps no disk, so run this again whenever its pod restarts.
#   bash deploy/scripts/jenkins-jobs.sh                                  # jobs only
#   bash deploy/scripts/jenkins-jobs.sh visign-model EPOCHS=1 N_AUGMENT=5 MIN_MACRO_F1=0
#   bash deploy/scripts/jenkins-jobs.sh visign-web
set -euo pipefail
cd "$(dirname "$0")/../.."
. deploy/scripts/staging-env.sh
PORT=${PORT:-18080}
URL="http://127.0.0.1:$PORT"

k -n jenkins rollout status statefulset/jenkins --timeout=600s
PASSWORD=$(k -n jenkins get secret jenkins -o jsonpath='{.data.jenkins-admin-password}' | base64 -d)
JAR=$(mktemp)
if command -v cygpath >/dev/null; then JAR=$(cygpath -m "$JAR"); fi   # curl.exe needs a Windows path, and -o /dev/null fails for the same reason
# kubectl directly, not k(): $! must be the process that the trap kills.
kubectl --context "$KUBE_CONTEXT" -n jenkins port-forward svc/jenkins "$PORT:8080" >/dev/null 2>&1 &
PF=$!
trap 'kill $PF 2>/dev/null || true; rm -f "$JAR"' EXIT
for _ in $(seq 1 30); do curl -sf "$URL/login" >/dev/null && break; sleep 2; done

api() { curl -sS --fail-with-body -u "admin:$PASSWORD" -b "$JAR" -c "$JAR" "$@"; }
# Password logins need a CSRF crumb tied to the same session cookie.
CRUMB=$(api "$URL/crumbIssuer/api/json" | sed -E 's/.*"crumb":"([^"]+)".*/\1/')

job() {  # <name> <xml>
  local target="$URL/createItem?name=$1"
  if api "$URL/job/$1/config.xml" >/dev/null 2>&1; then target="$URL/job/$1/config.xml"; fi
  api -H "Jenkins-Crumb: $CRUMB" -H "Content-Type: application/xml" --data-binary "@$2" "$target" >/dev/null >/dev/null
  echo "job $1 ready"
}
job visign-model deploy/k8s/jenkins/model-job.xml
job visign-web deploy/k8s/jenkins/web-job.xml

if [ $# -gt 0 ]; then
  name=$1; shift
  if [ "$name" = visign-model ]; then
    args=()
    for pair in "$@"; do args+=(--data-urlencode "$pair"); done
    [ ${#args[@]} -gt 0 ] || args=(--data-urlencode "SEED=42")
    api -H "Jenkins-Crumb: $CRUMB" "${args[@]}" "$URL/job/$name/buildWithParameters" >/dev/null
  else
    api -H "Jenkins-Crumb: $CRUMB" -X POST "$URL/job/$name/build" >/dev/null
  fi
  echo "started $name"
fi
