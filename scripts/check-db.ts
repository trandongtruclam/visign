import "dotenv/config";

import { sql } from "drizzle-orm";

async function main() {
  const { default: db } = await import("../db/drizzle");
  const result = await db.execute(sql`select 1 as ok`);
  const rows = "rows" in result ? result.rows : result;
  console.log(JSON.stringify(rows));
}

main().catch((error: unknown) => {
  const message = error instanceof Error ? error.message : "database check failed";
  const safe = message.replace(/postgres(?:ql)?:\/\/\S+/gi, "postgresql://***");
  console.error(safe.split("\n")[0]);
  process.exit(1);
});
