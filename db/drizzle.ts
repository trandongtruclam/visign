import { drizzle } from "drizzle-orm/node-postgres";
import { Pool } from "pg";

import * as schema from "./schema";

const connectionString = process.env.DATABASE_URL;

if (!connectionString) {
  throw new Error("DATABASE_URL is not defined");
}

// Neon and RDS PostgreSQL 16 (rds.force_ssl=1) both require TLS.
// rejectUnauthorized is false until the Amazon RDS CA bundle is mounted in the image.
const useTls =
  connectionString.includes("neon.tech") ||
  connectionString.includes("rds.amazonaws.com");

const pool = new Pool({
  connectionString,
  ssl: useTls ? { rejectUnauthorized: false } : undefined,
});

const db = drizzle(pool, { schema });

export default db;
