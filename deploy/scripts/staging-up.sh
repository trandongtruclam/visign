#!/usr/bin/env bash
# Install or refresh everything that runs on the staging EKS cluster after `terraform apply`.
#   bash deploy/scripts/staging-up.sh
# The very first run pushes visign-model:local and visign-web:local. Later runs keep what Jenkins released.
set -euo pipefail
cd "$(dirname "$0")/../.."
. deploy/scripts/staging-env.sh
require_account
METRICS_SERVER=https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.8.0/components.yaml

aws eks update-kubeconfig --name "$CLUSTER" --alias "$KUBE_CONTEXT" >/dev/null
k get nodes

# Model: digest of the Approved version in the registry. Web: newest image Jenkins built. Empty when there is none.
released_digest() {  # <repository>
  local bucket="$CLUSTER-artifacts-$ACCOUNT" version
  if [ "$1" = visign-model ]; then
    version=$(aws s3 cp "s3://$bucket/registry/registry.json" - 2>/dev/null \
      | node -p 'JSON.parse(require("fs").readFileSync(0, "utf8")).approved || ""' 2>/dev/null) || return 0
    [ -n "$version" ] || return 0
    aws s3 cp "s3://$bucket/registry/models/$version/metadata.json" - 2>/dev/null \
      | node -p 'JSON.parse(require("fs").readFileSync(0, "utf8")).image_digest || ""' 2>/dev/null || true
  else
    aws ecr describe-images --repository-name "$1" --output text 2>/dev/null \
      --query "sort_by(imageDetails[?imageTags && starts_with(imageTags[0], 'jenkins-')], &imagePushedAt)[-1].imageDigest" \
      | tr -d '\r' || true
  fi
}

# Sets IMAGE to the running image, the last released one, or pushes the local one on the very first run.
resolve_image() {  # <deployment> <repository>
  local id tag digest
  IMAGE=$(k -n visign get deployment "$1" -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null || true)
  case "$IMAGE" in "$REGISTRY/$2@"*) echo "$1 keeps $IMAGE"; return;; esac

  # New cluster, but ECR may already hold a released image from before a shutdown.
  digest=$(released_digest "$2")
  case "$digest" in sha256:*) IMAGE="$REGISTRY/$2@$digest"; echo "$1 restores $IMAGE"; return;; esac

  id=$(docker image inspect "$2:local" --format '{{.Id}}' 2>/dev/null | tr -d '\r') || die "build $2:local first"
  id=${id#sha256:}; tag="bootstrap-${id:0:12}"
  if ! aws ecr describe-images --repository-name "$2" --image-ids "imageTag=$tag" >/dev/null 2>&1; then
    aws ecr get-login-password | docker login --username AWS --password-stdin "$REGISTRY"
    docker tag "$2:local" "$REGISTRY/$2:$tag"
    docker push "$REGISTRY/$2:$tag"
  fi
  digest=$(aws ecr describe-images --repository-name "$2" --image-ids "imageTag=$tag" \
    --query 'imageDetails[0].imageDigest' --output text | tr -d '\r')
  IMAGE="$REGISTRY/$2@$digest"
  echo "$1 starts from $IMAGE"
}
resolve_image model-api visign-model; MODEL_IMAGE=$IMAGE
resolve_image web visign-web; WEB_IMAGE=$IMAGE

WAF_ARN=$(aws wafv2 list-web-acls --scope REGIONAL --query "WebACLs[?Name=='$CLUSTER-web'].ARN | [0]" --output text | tr -d '\r')
case "$WAF_ARN" in arn:*) ;; *) die "WAF $CLUSTER-web not found. Did terraform apply finish?";; esac

k apply -f "$METRICS_SERVER"   # HPA reads CPU from here

kubectl kustomize deploy/k8s/overlays/staging | sed \
  -e "s|$REGISTRY/visign-model:set-by-staging-up|$MODEL_IMAGE|" \
  -e "s|$REGISTRY/visign-web:set-by-staging-up|$WEB_IMAGE|" \
  -e "s|WAF_ACL_ARN|$WAF_ARN|" | k apply -f -
k apply -f deploy/k8s/jenkins/rbac.yaml

# Pull the current SSM values, then restart web because env vars are read only at start.
k -n visign annotate externalsecret web-secrets force-sync="$(date +%s)" --overwrite
k -n visign wait --for=condition=Ready externalsecret/web-secrets --timeout=120s
sleep 5
k -n visign rollout restart deployment/web
k -n visign rollout status deployment/model-api --timeout=300s
k -n visign rollout status deployment/web --timeout=300s

bash deploy/scripts/monitoring-up.sh

echo "waiting for the load balancer address"
HOST=""
for _ in $(seq 1 30); do
  HOST=$(k -n visign get ingress visign -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
  [ -n "$HOST" ] && break
  sleep 10
done
[ -n "$HOST" ] || die "no ALB yet, check: kubectl -n kube-system logs deploy/aws-load-balancer-controller"
echo "web: http://$HOST"
