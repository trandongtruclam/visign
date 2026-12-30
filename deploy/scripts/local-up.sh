#!/usr/bin/env bash
# The whole staging system on this machine: kind, Jenkins, monitoring, and local S3, registry and Postgres.
#   bash deploy/scripts/local-up.sh
# Safe to run again, also after a reboot. Needs docker, kind, kubectl, node, AWS CLI, and the images
# visign-model:local and visign-web:local for the very first run.
set -euo pipefail
cd "$(dirname "$0")/../.."
. deploy/scripts/local-env.sh
export MSYS_NO_PATHCONV=1
CLUSTER=visign-local
PUSH=localhost:5001 PULL=visign-registry:5000   # the same registry, seen from this machine and from the cluster
METRICS_SERVER=https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.8.0/components.yaml

die() { echo "ERROR: $*" >&2; exit 1; }
k() { kubectl --context "$KUBE_CONTEXT" "$@"; }
native() { if command -v cygpath >/dev/null; then cygpath -m "$1"; else echo "$1"; fi; }
dotenv() { sed -n "s/^$1=//p" .env | tail -1 | tr -d '\r' | sed -E "s/^\"(.*)\"$/\1/; s/^'(.*)'$/\1/"; }
[ -f .env ] || die ".env not found in $(pwd)"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT

echo "== cluster"
if kind get clusters 2>/dev/null | grep -qx "$CLUSTER"; then
  docker start $(kind get nodes --name "$CLUSTER" | tr -d '\r') >/dev/null
else
  kind create cluster --name "$CLUSTER" --config deploy/local/kind.yaml
fi
for _ in $(seq 1 60); do k get nodes >/dev/null 2>&1 && break; sleep 2; done
k wait --for=condition=Ready nodes --all --timeout=180s

echo "== S3, registry and database"
docker compose -f deploy/local/docker-compose.yml up -d
for node in $(kind get nodes --name "$CLUSTER" | tr -d '\r'); do   # the local registry speaks plain HTTP
  docker exec "$node" sh -c "mkdir -p /etc/containerd/certs.d/$PULL && echo '[host.\"http://$PULL\"]' > /etc/containerd/certs.d/$PULL/hosts.toml"
done
for _ in $(seq 1 60); do aws s3 ls >/dev/null 2>&1 && break; sleep 2; done
aws s3api head-bucket --bucket "$BUCKET" >/dev/null 2>&1 || aws s3 mb "s3://$BUCKET"
for _ in $(seq 1 30); do docker exec visign-db pg_isready -q -h 127.0.0.1 -U visign && break; sleep 2; done
DATABASE_URL=postgresql://visign:visign@127.0.0.1:5433/visign bash deploy/scripts/db-init.sh

echo "== images"
approved_digest() {
  local version
  version=$(aws s3 cp "s3://$BUCKET/registry/registry.json" - 2>/dev/null \
    | node -p 'JSON.parse(require("fs").readFileSync(0, "utf8")).approved || ""' 2>/dev/null) || return 0
  [ -n "$version" ] || return 0
  aws s3 cp "s3://$BUCKET/registry/models/$version/metadata.json" - 2>/dev/null \
    | node -p 'JSON.parse(require("fs").readFileSync(0, "utf8")).image_digest || ""' 2>/dev/null || true
}
# Sets IMAGE_REF to the running image, else the Approved model, else the local build.
resolve_image() {  # <deployment> <repository>
  local digest=""
  IMAGE_REF=$(k -n visign get deployment "$1" -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null || true)
  case "$IMAGE_REF" in "$PULL/$2@"*) echo "$1 keeps $IMAGE_REF"; return;; esac
  [ "$2" != visign-model ] || digest=$(approved_digest)
  case "$digest" in sha256:*) ;; *)
    docker image inspect "$2:local" >/dev/null 2>&1 || die "build $2:local first"
    docker tag "$2:local" "$PUSH/$2:bootstrap"
    docker push -q "$PUSH/$2:bootstrap" >/dev/null
    digest=$(docker image inspect "$PUSH/$2:bootstrap" --format '{{range .RepoDigests}}{{println .}}{{end}}' \
      | tr -d '\r' | sed -n "s|^$PUSH/$2@||p" | head -1)
    [ -n "$digest" ] || die "no digest for $2";;
  esac
  IMAGE_REF="$PULL/$2@$digest"
  echo "$1 starts from $IMAGE_REF"
}
resolve_image model-api visign-model; MODEL_IMAGE=$IMAGE_REF
resolve_image web visign-web; WEB_IMAGE=$IMAGE_REF

echo "== application"
curl -fsSL "$METRICS_SERVER" \
  | sed 's|- --metric-resolution=15s|&\n        - --kubelet-insecure-tls|' | k apply -f - >/dev/null   # HPA reads CPU from here
k apply -f deploy/k8s/overlays/local/namespace.yaml
{
  for name in $(sed -nE 's/^([A-Z0-9_]+)=.*/\1/p' .env | sort -u | grep -vxE 'DATABASE_URL|MODEL_SERVER_URL|NEXT_PUBLIC_APP_URL'); do
    echo "$name=$(dotenv "$name")"
  done
  echo "DATABASE_URL=postgresql://visign:visign@visign-db:5432/visign"
  echo "NEXT_PUBLIC_APP_URL=http://localhost:8088"
} > "$TMP/web.env"
k -n visign create secret generic web-secrets --from-env-file="$(native "$TMP/web.env")" --dry-run=client -o yaml | k apply -f -
rm "$TMP/web.env"
kubectl kustomize deploy/k8s/overlays/local | sed \
  -e "s|$PULL/visign-model:set-by-local-up|$MODEL_IMAGE|" \
  -e "s|$PULL/visign-web:set-by-local-up|$WEB_IMAGE|" | k apply -f -
k -n visign rollout restart deployment/web   # env vars are read only at start
k -n visign rollout status deployment/model-api --timeout=600s
k -n visign rollout status deployment/web --timeout=600s

echo "== monitoring"
bash deploy/scripts/monitoring-up.sh

echo "== jenkins"
k apply -f deploy/k8s/jenkins/rbac.yaml
sed "s|CLERK_PUBLISHABLE_KEY_FROM_ENV|$(dotenv NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY)|" deploy/local/jenkins-values.yaml > "$TMP/values.yaml"
kind get kubeconfig --name "$CLUSTER" --internal > "$TMP/kubeconfig"
docker run --rm --network kind -v "$(native "$TMP"):/w:ro" -e KUBECONFIG=/w/kubeconfig alpine/helm:3.18.4 \
  upgrade --install jenkins jenkins --repo https://charts.jenkins.io --version 5.14.10 \
  --namespace jenkins --create-namespace -f /w/values.yaml --wait --timeout 15m >/dev/null
bash deploy/scripts/jenkins-jobs.sh

echo
echo "web: http://localhost:8088"
