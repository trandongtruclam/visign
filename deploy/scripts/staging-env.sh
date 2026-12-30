# Shared by the staging scripts. Source it, do not run it.
export MSYS_NO_PATHCONV=1   # Git Bash would rewrite "/visign-staging/..." into a Windows path
export AWS_DEFAULT_REGION=us-east-2
export AWS_PAGER=""
ACCOUNT=569486437992
CLUSTER=visign-staging
REGISTRY="$ACCOUNT.dkr.ecr.$AWS_DEFAULT_REGION.amazonaws.com"
KUBE_CONTEXT=${KUBE_CONTEXT:-visign-staging}
export KUBE_CONTEXT

die() { echo "ERROR: $*" >&2; exit 1; }
k() { kubectl --context "$KUBE_CONTEXT" "$@"; }

require_account() {
  local actual
  actual=$(aws sts get-caller-identity --query Account --output text | tr -d '\r') \
    || die "AWS CLI is not logged in. Run 'aws configure' with a valid access key."
  [ "$actual" = "$ACCOUNT" ] || die "logged in to account $actual, expected $ACCOUNT"
}
