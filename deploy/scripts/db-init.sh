#!/usr/bin/env bash
# Create the schema in $DATABASE_URL and seed the lessons when it is empty.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${DATABASE_URL:?}"

npx drizzle-kit push

courses=$(node -e '
const { Pool } = require("pg");
const pool = new Pool({ connectionString: process.env.DATABASE_URL });
pool.query("select count(*)::int as n from courses").then((r) => { console.log(r.rows[0].n); return pool.end(); });
')
# The seed script deletes every table first, including learner progress.
if [ "$courses" = "0" ]; then
  npm run db:prod
else
  echo "database already has $courses courses, seed skipped"
fi
