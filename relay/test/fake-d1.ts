// テスト用の D1 もどき（Node 組み込みの node:sqlite）。prepare/bind/first/all/run/batch だけ
import { DatabaseSync } from "node:sqlite";
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import type { RelayDB, Stmt } from "../src/index";

export function fakeD1(): RelayDB & { raw: DatabaseSync } {
  const raw = new DatabaseSync(":memory:");
  const dir = join(__dirname, "..", "migrations");
  for (const f of readdirSync(dir).filter((n) => n.endsWith(".sql")).sort()) raw.exec(readFileSync(join(dir, f), "utf8"));
  const norm = (v: unknown) => (v === undefined ? null : v) as any;
  const stmt = (sql: string, args: unknown[] = []): Stmt => ({
    bind: (...values: unknown[]) => stmt(sql, values),
    first: async <T>() => (raw.prepare(sql).get(...args.map(norm)) as T) ?? null,
    all: async <T>() => ({ results: raw.prepare(sql).all(...args.map(norm)) as T[] }),
    run: async () => raw.prepare(sql).run(...args.map(norm)),
  });
  return {
    raw,
    prepare: (sql: string) => stmt(sql),
    batch: async (stmts: Stmt[]) => {
      raw.exec("BEGIN");
      try {
        const out = [];
        for (const s of stmts) out.push(await s.run());
        raw.exec("COMMIT");
        return out;
      } catch (e) {
        raw.exec("ROLLBACK");
        throw e;
      }
    },
  };
}
