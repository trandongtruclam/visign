#!/usr/bin/env bash
# Copy application secrets from .env to SSM Parameter Store. Prints names only.
# DATABASE_URL is skipped on purpose: Terraform writes the RDS one.
#   bash deploy/scripts/staging-secrets.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
. deploy/scripts/staging-env.sh
require_account
[ -f .env ] || die ".env not found in $(pwd)"

put() {  # <env name> <parameter name> <type>
  local value
  value=$(sed -n "s/^$1=//p" .env | tail -1 | tr -d '\r' | sed -E "s/^\"(.*)\"$/\1/; s/^'(.*)'$/\1/")
  if [ -z "$value" ]; then echo "skip $1 (empty in .env)"; return; fi
  aws ssm put-parameter --name "/$CLUSTER/$2" --type "$3" --value "$value" --overwrite >/dev/null
  echo "ok   /$CLUSTER/$2"
}

put NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY clerk-publishable-key String
put CLERK_SECRET_KEY clerk-secret-key SecureString
put CLERK_ADMIN_IDS clerk-admin-ids SecureString
put OPENAI_API_KEY openai-api-key SecureString
put STRIPE_API_SECRET_KEY stripe-api-secret-key SecureString
put STRIPE_WEBHOOK_SECRET stripe-webhook-secret SecureString
