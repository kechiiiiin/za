// 座の中継（za-relay）。Mac の座と iPhone の間で、担当の一覧・会話・依頼を受け渡す。
//
//   Mac（MAC_TOKEN）   PUT  /mac/state                 担当の一覧と状態をまとめて上書き
//                      PUT  /mac/conv/:id              担当の会話（表示用の項目・直近の分）。中身が変われば rev を進める
//                      GET  /mac/requests              未受け取りの依頼を返し、受け取り済みにする（Mac の最終接続も更新）
//                      POST /mac/requests/:id/delivered 会話に渡した（添えた写真もここで消す）
//                      GET  /mac/attachments/:id       依頼に添えた写真の中身（image/jpeg などのバイト列）
//   iPhone（PHONE_TOKEN） GET  /phone/state             担当の一覧＋Mac の最終接続
//                      GET  /phone/conv/:id?rev=n      変わっていなければ {unchanged:true}
//                      POST /phone/requests            {tanto_id, text, client_id, attachments?: [{mime, data(base64)}]} → {id}
//                                                      （client_id で二重送信を1件に。写真は最大4枚・1枚 1.2MB まで・超えたら 413。
//                                                        写真があれば text は空でよい。依頼と写真は1回の POST でまとめて入れる）
//                      GET  /phone/requests?tanto=id   自分の依頼の状態（送信中／届いた）
//
// 鍵: Authorization: Bearer <合言葉>。Mac の口は MAC_TOKEN だけ、iPhone の口は PHONE_TOKEN だけを通す。
// 合言葉が未設定・空・不一致はすべて 401（fail-closed）。比較は時間一定（SHA-256 を取ってから全バイトを比べる）。

export interface Stmt {
  bind(...values: unknown[]): Stmt;
  first<T = Record<string, unknown>>(): Promise<T | null>;
  all<T = Record<string, unknown>>(): Promise<{ results: T[] }>;
  run(): Promise<unknown>;
}
export interface RelayDB {
  prepare(sql: string): Stmt;
  batch(stmts: Stmt[]): Promise<unknown[]>;
}

export interface Env {
  DB: RelayDB;
  MAC_TOKEN?: string;
  PHONE_TOKEN?: string;
}

/** 受け取ったまま会話に渡されない依頼を、もう一度 Mac に渡すまでの秒数（Mac が途中で落ちたとき） */
export const REOFFER_SECONDS = 120;
/** 渡し終えた依頼を消すまでの日数 */
export const KEEP_DAYS = 7;
const MAX_TEXT = 20000;
const MAX_ITEMS_JSON = 900_000;
const MAX_TANTO = 90; // D1 は1文に束ねられる値が100個まで（NOT IN の分）
/** 1つの依頼に添えられる写真の数 */
export const MAX_ATTACHMENTS = 4;
/** 写真1枚の大きさの上限（バイト）。base64 にして約 1.6MB ＝ D1 の1行（2MB）に収まる */
export const MAX_ATTACHMENT_BYTES = 1_200_000;
const MIMES = new Set(["image/jpeg", "image/png"]);
const B64 = /^[A-Za-z0-9+/]+={0,2}$/;

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
  });
const unauthorized = () => json({ error: "unauthorized" }, 401);
const bad = (why: string) => json({ error: why }, 400);
const notFound = () => json({ error: "not found" }, 404);
const tooLarge = (why: string) => json({ error: why }, 413);

/** 時間一定の比較。期待値が未設定・空なら必ず false */
export async function tokenMatches(header: string | null, expected: string | undefined): Promise<boolean> {
  if (!expected || !header) return false;
  const m = /^Bearer (.+)$/.exec(header);
  if (!m) return false;
  const enc = new TextEncoder();
  const [a, b] = await Promise.all([
    crypto.subtle.digest("SHA-256", enc.encode(m[1])),
    crypto.subtle.digest("SHA-256", enc.encode(expected)),
  ]);
  const x = new Uint8Array(a), y = new Uint8Array(b);
  let diff = 0;
  for (let i = 0; i < x.length; i++) diff |= x[i] ^ y[i];
  return diff === 0;
}

const iso = (d: Date) => d.toISOString();

async function readJSON(req: Request): Promise<any> {
  try { return await req.json(); } catch { return undefined; }
}

const isStr = (v: unknown, max = 1000): v is string => typeof v === "string" && v.length > 0 && v.length <= max;
const ID = /^[A-Za-z0-9_.-]{1,100}$/;

export async function handle(req: Request, env: Env, now: Date = new Date()): Promise<Response> {
  const url = new URL(req.url);
  const path = url.pathname.replace(/\/+$/, "");
  const parts = path.split("/").filter(Boolean);
  const side = parts[0];
  if (side !== "mac" && side !== "phone") return notFound();
  const ok = await tokenMatches(req.headers.get("authorization"), side === "mac" ? env.MAC_TOKEN : env.PHONE_TOKEN);
  if (!ok) return unauthorized();
  const db = env.DB;
  const m = req.method;

  if (side === "mac") {
    // Mac が来た（どの口でも最終接続を進める）
    await db.prepare("INSERT INTO mac_seen (id, at) VALUES (1, ?) ON CONFLICT(id) DO UPDATE SET at = excluded.at")
      .bind(iso(now)).run();

    if (m === "PUT" && parts[1] === "state" && parts.length === 2) return putState(req, db, now);
    if (m === "PUT" && parts[1] === "conv" && parts.length === 3) return putConv(req, db, parts[2], now);
    if (m === "GET" && parts[1] === "requests" && parts.length === 2) return pickRequests(db, now);
    if (m === "POST" && parts[1] === "requests" && parts[3] === "delivered" && parts.length === 4)
      return delivered(db, parts[2], now);
    if (m === "GET" && parts[1] === "attachments" && parts.length === 3) return getAttachment(db, parts[2]);
    return notFound();
  }

  if (m === "GET" && parts[1] === "state" && parts.length === 2) return phoneState(db, now);
  if (m === "GET" && parts[1] === "conv" && parts.length === 3) return phoneConv(db, parts[2], url.searchParams.get("rev"));
  if (m === "POST" && parts[1] === "requests" && parts.length === 2) return postRequest(req, db, now);
  if (m === "GET" && parts[1] === "requests" && parts.length === 2) return phoneRequests(db, url.searchParams.get("tanto"));
  return notFound();
}

// ---------------- Mac ----------------

type TantoIn = { id: string; name: string; status: string; status_at?: string | null; preview?: string; tasks?: number; folder?: string | null };
const STATUSES = new Set(["idle", "running", "waiting", "done", "interrupted"]);

async function putState(req: Request, db: RelayDB, now: Date) {
  const body = await readJSON(req);
  const list: TantoIn[] | undefined = body?.tantos;
  if (!Array.isArray(list) || list.length > MAX_TANTO) return bad("tantos がありません");
  for (const t of list) {
    if (!t || !ID.test(t.id ?? "") || !isStr(t.name, 200) || !STATUSES.has(t.status)) return bad("担当の形が違います");
    if (t.folder != null && (typeof t.folder !== "string" || t.folder.length > 200)) return bad("フォルダの形が違います");
  }
  const at = iso(now);
  const stmts: Stmt[] = [];
  const ids = list.map((t) => t.id);
  // 一覧から消えた担当は、会話ごと消す
  const placeholders = ids.map(() => "?").join(",");
  if (ids.length) {
    stmts.push(db.prepare(`DELETE FROM tanto WHERE id NOT IN (${placeholders})`).bind(...ids));
    stmts.push(db.prepare(`DELETE FROM conv WHERE tanto_id NOT IN (${placeholders})`).bind(...ids));
  } else {
    stmts.push(db.prepare("DELETE FROM tanto"));
    stmts.push(db.prepare("DELETE FROM conv"));
  }
  list.forEach((t, i) => {
    stmts.push(db.prepare(
      `INSERT INTO tanto (id, name, status, status_at, preview, tasks, ord, updated_at, folder) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
       ON CONFLICT(id) DO UPDATE SET name = excluded.name, status = excluded.status, status_at = excluded.status_at,
         preview = excluded.preview, tasks = excluded.tasks, ord = excluded.ord, updated_at = excluded.updated_at,
         folder = excluded.folder`,
    ).bind(t.id, t.name, t.status, t.status_at ?? null, String(t.preview ?? "").slice(0, 500),
      Number.isFinite(t.tasks) ? Math.max(0, Math.floor(t.tasks as number)) : 0, i, at,
      typeof t.folder === "string" && t.folder.trim() ? t.folder.trim() : null));
  });
  await db.batch(stmts);
  return json({ ok: true, count: list.length });
}

async function putConv(req: Request, db: RelayDB, id: string, now: Date) {
  if (!ID.test(id)) return bad("担当の id が違います");
  const body = await readJSON(req);
  if (!Array.isArray(body?.items)) return bad("items がありません");
  const itemsJSON = JSON.stringify(body.items);
  if (itemsJSON.length > MAX_ITEMS_JSON) return bad("会話が大きすぎます");
  const known = await db.prepare("SELECT id FROM tanto WHERE id = ?").bind(id).first();
  if (!known) return notFound();
  const cur = await db.prepare("SELECT items_json, rev FROM conv WHERE tanto_id = ?").bind(id)
    .first<{ items_json: string; rev: number }>();
  if (cur && cur.items_json === itemsJSON) return json({ ok: true, rev: cur.rev, changed: false });
  const rev = (cur?.rev ?? 0) + 1;
  await db.prepare(
    `INSERT INTO conv (tanto_id, items_json, rev, updated_at) VALUES (?, ?, ?, ?)
     ON CONFLICT(tanto_id) DO UPDATE SET items_json = excluded.items_json, rev = excluded.rev, updated_at = excluded.updated_at`,
  ).bind(id, itemsJSON, rev, iso(now)).run();
  return json({ ok: true, rev, changed: true });
}

async function pickRequests(db: RelayDB, now: Date) {
  const at = iso(now);
  const reoffer = iso(new Date(now.getTime() - REOFFER_SECONDS * 1000));
  const old = iso(new Date(now.getTime() - KEEP_DAYS * 86400 * 1000));
  await db.prepare("DELETE FROM requests WHERE delivered_at IS NOT NULL AND delivered_at < ?").bind(old).run();
  // 渡し終えた・消えた依頼の写真が残っていれば掃除する（delivered で消し損ねた分）
  await db.prepare(
    `DELETE FROM attachments WHERE request_id NOT IN (SELECT id FROM requests WHERE delivered_at IS NULL)`,
  ).run();
  const { results } = await db.prepare(
    `SELECT id, tanto_id, text, created_at FROM requests
     WHERE delivered_at IS NULL AND (picked_at IS NULL OR picked_at < ?)
     ORDER BY created_at, id LIMIT 50`,
  ).bind(reoffer).all<{ id: string; tanto_id: string; text: string; created_at: string }>();
  if (results.length) {
    await db.batch(results.map((r) => db.prepare("UPDATE requests SET picked_at = ? WHERE id = ?").bind(at, r.id)));
  }
  // 写真の id 一覧（依頼の中の順）。LIMIT 50 なので束ねる値は100個に収まる
  const ids = results.map((r) => r.id);
  const atts = new Map<string, string[]>();
  if (ids.length) {
    const { results: rows } = await db.prepare(
      `SELECT id, request_id FROM attachments WHERE request_id IN (${ids.map(() => "?").join(",")}) ORDER BY request_id, idx`,
    ).bind(...ids).all<{ id: string; request_id: string }>();
    for (const a of rows) atts.set(a.request_id, [...(atts.get(a.request_id) ?? []), a.id]);
  }
  return json({ requests: results.map((r) => ({ ...r, attachments: atts.get(r.id) ?? [] })) });
}

async function delivered(db: RelayDB, id: string, now: Date) {
  const row = await db.prepare("SELECT id, delivered_at FROM requests WHERE id = ?").bind(id).first<{ delivered_at: string | null }>();
  if (!row) return notFound();
  if (!row.delivered_at) {
    await db.batch([
      db.prepare("UPDATE requests SET delivered_at = ?, picked_at = COALESCE(picked_at, ?) WHERE id = ?")
        .bind(iso(now), iso(now), id),
      // Mac が手元に保存してから delivered を返すので、写真はもう要らない
      db.prepare("DELETE FROM attachments WHERE request_id = ?").bind(id),
    ]);
  }
  return json({ ok: true });
}

async function getAttachment(db: RelayDB, id: string) {
  if (!ID.test(id)) return bad("添付の id が違います");
  const row = await db.prepare("SELECT mime, data_b64 FROM attachments WHERE id = ?").bind(id)
    .first<{ mime: string; data_b64: string }>();
  if (!row) return notFound();
  const bin = atob(row.data_b64);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  return new Response(bytes, {
    status: 200,
    headers: { "content-type": row.mime, "content-length": String(bytes.length), "cache-control": "no-store" },
  });
}

// ---------------- iPhone ----------------

async function phoneState(db: RelayDB, now: Date) {
  const { results } = await db.prepare(
    "SELECT id, name, status, status_at, preview, tasks, folder, updated_at FROM tanto ORDER BY ord, id",
  ).all();
  const seen = await db.prepare("SELECT at FROM mac_seen WHERE id = 1").first<{ at: string }>();
  return json({ tantos: results, mac_seen: seen?.at ?? null, now: iso(now) });
}

async function phoneConv(db: RelayDB, id: string, rev: string | null) {
  if (!ID.test(id)) return bad("担当の id が違います");
  const row = await db.prepare("SELECT items_json, rev, updated_at FROM conv WHERE tanto_id = ?").bind(id)
    .first<{ items_json: string; rev: number; updated_at: string }>();
  if (!row) return json({ rev: 0, items: [], updated_at: null });
  if (rev !== null && Number(rev) === row.rev) return json({ unchanged: true, rev: row.rev });
  return json({ rev: row.rev, items: JSON.parse(row.items_json), updated_at: row.updated_at });
}

async function postRequest(req: Request, db: RelayDB, now: Date) {
  const body = await readJSON(req);
  const tanto = body?.tanto_id, text = body?.text, client = body?.client_id;
  if (!isStr(tanto, 100) || !ID.test(tanto)) return bad("tanto_id がありません");
  const parsed = parseAttachments(body?.attachments);
  if (parsed instanceof Response) return parsed;
  // 写真があれば本文は空でよい
  if (typeof text !== "string" || text.length > MAX_TEXT || (!text.trim() && !parsed.length)) return bad("text がありません");
  if (!isStr(client, 100)) return bad("client_id がありません");
  const dup = await db.prepare("SELECT id, created_at FROM requests WHERE client_id = ?").bind(client)
    .first<{ id: string; created_at: string }>();
  if (dup) return json({ id: dup.id, created_at: dup.created_at, duplicate: true });
  const known = await db.prepare("SELECT id FROM tanto WHERE id = ?").bind(tanto).first();
  if (!known) return notFound();
  const id = crypto.randomUUID();
  const at = iso(now);
  // 同時に同じ client_id が来たら UNIQUE で片方が無視される（INSERT OR IGNORE）→ 残った方を返す
  // 依頼と写真を1つの束で入れる。写真は「この id の依頼が入ったときだけ」入れる
  //（同時に同じ client_id が来て依頼が無視された側の写真を、宙に浮かせない）
  await db.batch([
    db.prepare(
      "INSERT OR IGNORE INTO requests (id, client_id, tanto_id, text, created_at, attachments) VALUES (?, ?, ?, ?, ?, ?)",
    ).bind(id, client, tanto, text, at, parsed.length),
    ...parsed.map((a, i) => db.prepare(
      `INSERT INTO attachments (id, request_id, idx, mime, data_b64, bytes, created_at)
       SELECT ?, ?, ?, ?, ?, ?, ? WHERE EXISTS (SELECT 1 FROM requests WHERE id = ? AND client_id = ?)`,
    ).bind(crypto.randomUUID(), id, i, a.mime, a.data, a.bytes, at, id, client)),
  ]);
  const row = await db.prepare("SELECT id, created_at FROM requests WHERE client_id = ?").bind(client)
    .first<{ id: string; created_at: string }>();
  return json({ id: row?.id ?? id, created_at: row?.created_at ?? at, duplicate: row?.id !== id }, 201);
}

type AttachmentIn = { mime: string; data: string; bytes: number };

/** 添付の形を確かめる。無ければ []・形が違えば 400・多すぎる／大きすぎれば 413 */
function parseAttachments(v: unknown): AttachmentIn[] | Response {
  if (v === undefined || v === null) return [];
  if (!Array.isArray(v)) return bad("attachments の形が違います");
  if (v.length > MAX_ATTACHMENTS) return tooLarge(`写真は ${MAX_ATTACHMENTS} 枚までです`);
  const out: AttachmentIn[] = [];
  for (const a of v) {
    const mime = a?.mime ?? "image/jpeg", data = a?.data;
    if (!MIMES.has(mime) || typeof data !== "string" || !data) return bad("写真の形が違います");
    // 大きさは中身を開く前に文字数で見る（base64 は 4文字で 3バイト）
    const bytes = Math.floor(data.length / 4) * 3 - (data.endsWith("==") ? 2 : data.endsWith("=") ? 1 : 0);
    if (bytes > MAX_ATTACHMENT_BYTES) return tooLarge("写真が大きすぎます");
    if (data.length % 4 !== 0 || !B64.test(data)) return bad("写真の形が違います");
    out.push({ mime, data, bytes });
  }
  return out;
}

async function phoneRequests(db: RelayDB, tanto: string | null) {
  if (!tanto || !ID.test(tanto)) return bad("tanto がありません");
  const { results } = await db.prepare(
    `SELECT id, client_id, tanto_id, text, created_at, picked_at, delivered_at, attachments FROM requests
     WHERE tanto_id = ? ORDER BY created_at DESC, id DESC LIMIT 30`,
  ).bind(tanto).all();
  return json({ requests: results });
}

export default {
  async fetch(req: Request, env: Env): Promise<Response> {
    try {
      return await handle(req, env);
    } catch (e) {
      // 中身（合言葉・依頼の本文）はログに出さない
      console.error("za-relay: error", (e as Error)?.name ?? "unknown");
      return json({ error: "internal" }, 500);
    }
  },
};
