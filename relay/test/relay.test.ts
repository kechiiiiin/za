import { describe, it, expect, beforeEach } from "vitest";
import { handle, tokenMatches, REOFFER_SECONDS, type Env } from "../src/index";
import { fakeD1 } from "./fake-d1";

const MAC = "mac-secret-for-tests";
const PHONE = "phone-secret-for-tests";
const T0 = new Date("2026-12-05T07:00:00Z");
const at = (sec: number) => new Date(T0.getTime() + sec * 1000);

let env: Env;
beforeEach(() => {
  env = { DB: fakeD1(), MAC_TOKEN: MAC, PHONE_TOKEN: PHONE };
});

function call(method: string, path: string, opts: { token?: string | null; body?: unknown; now?: Date; e?: Env } = {}) {
  const headers: Record<string, string> = { "content-type": "application/json" };
  if (opts.token !== null) headers.authorization = `Bearer ${opts.token ?? (path.startsWith("/mac") ? MAC : PHONE)}`;
  const req = new Request(`https://za.example.test${path}`, {
    method, headers, body: opts.body === undefined ? undefined : JSON.stringify(opts.body),
  });
  return handle(req, opts.e ?? env, opts.now ?? T0);
}
const body = async (r: Response) => r.json() as Promise<any>;

const tantos = [
  { id: "kakera-cho", name: "かけら帳", status: "waiting", status_at: null, preview: "【確認待ち】枠の色は？", tasks: 0 },
  { id: "za", name: "座", status: "running", status_at: "2026-12-05T06:57:00Z", preview: "タスク #4 にしました", tasks: 1 },
];

describe("認証", () => {
  it("合言葉が無い・違う・Bearer でないと 401", async () => {
    expect((await call("GET", "/phone/state", { token: null })).status).toBe(401);
    expect((await call("GET", "/phone/state", { token: "wrong" })).status).toBe(401);
    const r = await handle(new Request("https://za.example.test/phone/state", { headers: { authorization: PHONE } }), env, T0);
    expect(r.status).toBe(401);
  });

  it("Mac の口は MAC_TOKEN だけ、iPhone の口は PHONE_TOKEN だけ", async () => {
    expect((await call("GET", "/mac/requests", { token: PHONE })).status).toBe(401);
    expect((await call("GET", "/phone/state", { token: MAC })).status).toBe(401);
    expect((await call("GET", "/mac/requests")).status).toBe(200);
    expect((await call("GET", "/phone/state")).status).toBe(200);
  });

  it("secret が未設定・空なら、何を送っても 401（fail-closed）", async () => {
    const e1: Env = { DB: env.DB };
    expect((await call("GET", "/mac/requests", { e: e1, token: "" })).status).toBe(401);
    expect((await call("GET", "/mac/requests", { e: e1, token: "undefined" })).status).toBe(401);
    const e2: Env = { DB: env.DB, MAC_TOKEN: "", PHONE_TOKEN: "" };
    expect((await call("GET", "/mac/requests", { e: e2, token: "" })).status).toBe(401);
    expect((await call("GET", "/phone/state", { e: e2, token: "" })).status).toBe(401);
  });

  it("tokenMatches は長さが違っても例外を出さず false", async () => {
    expect(await tokenMatches("Bearer a", "abc")).toBe(false);
    expect(await tokenMatches("Bearer abc", "abc")).toBe(true);
    expect(await tokenMatches(null, "abc")).toBe(false);
  });

  it("知らない口は 404（認証の後）", async () => {
    expect((await call("GET", "/nope")).status).toBe(404);
    expect((await call("GET", "/phone/nope")).status).toBe(404);
  });
});

describe("状態と会話", () => {
  it("PUT /mac/state で上書きし、iPhone は一覧と Mac の最終接続を読む", async () => {
    expect((await call("PUT", "/mac/state", { body: { tantos }, now: at(5) })).status).toBe(200);
    const s = await body(await call("GET", "/phone/state", { now: at(9) }));
    expect(s.tantos.map((t: any) => t.id)).toEqual(["kakera-cho", "za"]);
    expect(s.tantos[1]).toMatchObject({ status: "running", tasks: 1, preview: "タスク #4 にしました" });
    expect(s.mac_seen).toBe(at(5).toISOString());
    expect(s.now).toBe(at(9).toISOString());

    // 一覧から消えた担当は会話ごと消える
    await call("PUT", "/mac/conv/za", { body: { items: [{ k: "her", text: "x" }] } });
    await call("PUT", "/mac/state", { body: { tantos: [tantos[0]] } });
    const s2 = await body(await call("GET", "/phone/state"));
    expect(s2.tantos.map((t: any) => t.id)).toEqual(["kakera-cho"]);
    expect((await body(await call("GET", "/phone/conv/za"))).items).toEqual([]);
  });

  it("形の違う一覧は 400", async () => {
    expect((await call("PUT", "/mac/state", { body: { tantos: [{ id: "a b", name: "x", status: "idle" }] } })).status).toBe(400);
    expect((await call("PUT", "/mac/state", { body: { tantos: [{ id: "a", name: "x", status: "??" }] } })).status).toBe(400);
    expect((await call("PUT", "/mac/state", { body: {} })).status).toBe(400);
  });

  it("会話は中身が変わったときだけ rev が進み、同じ rev なら unchanged", async () => {
    await call("PUT", "/mac/state", { body: { tantos } });
    const items = [{ k: "me", text: "直して" }, { k: "her", text: "直しましたわ" }];
    const r1 = await body(await call("PUT", "/mac/conv/kakera-cho", { body: { items } }));
    expect(r1).toMatchObject({ rev: 1, changed: true });
    const r2 = await body(await call("PUT", "/mac/conv/kakera-cho", { body: { items } }));
    expect(r2).toMatchObject({ rev: 1, changed: false });
    const g1 = await body(await call("GET", "/phone/conv/kakera-cho"));
    expect(g1).toMatchObject({ rev: 1, items });
    expect(await body(await call("GET", "/phone/conv/kakera-cho?rev=1"))).toEqual({ unchanged: true, rev: 1 });
    await call("PUT", "/mac/conv/kakera-cho", { body: { items: [...items, { k: "tools", count: 2 }] } });
    const g2 = await body(await call("GET", "/phone/conv/kakera-cho?rev=1"));
    expect(g2.rev).toBe(2);
    expect(g2.items).toHaveLength(3);
  });

  it("一覧に無い担当の会話は 404", async () => {
    expect((await call("PUT", "/mac/conv/ghost", { body: { items: [] } })).status).toBe(404);
  });
});

describe("依頼", () => {
  beforeEach(async () => {
    await call("PUT", "/mac/state", { body: { tantos } });
  });

  it("二重送信（同じ client_id）は1件にまとまる", async () => {
    const send = { tanto_id: "kakera-cho", text: "灰色でいい、出して", client_id: "c-1" };
    const a = await call("POST", "/phone/requests", { body: send, now: at(1) });
    expect(a.status).toBe(201);
    const b = await body(await call("POST", "/phone/requests", { body: send, now: at(2) }));
    const a1 = await body(a);
    expect(b.id).toBe(a1.id);
    expect(b.duplicate).toBe(true);
    const list = await body(await call("GET", "/phone/requests?tanto=kakera-cho"));
    expect(list.requests).toHaveLength(1);
    const picked = await body(await call("GET", "/mac/requests"));
    expect(picked.requests).toHaveLength(1);
  });

  it("知らない担当・空の本文・client_id 無しは受けない", async () => {
    expect((await call("POST", "/phone/requests", { body: { tanto_id: "ghost", text: "x", client_id: "c" } })).status).toBe(404);
    expect((await call("POST", "/phone/requests", { body: { tanto_id: "za", text: "  ", client_id: "c" } })).status).toBe(400);
    expect((await call("POST", "/phone/requests", { body: { tanto_id: "za", text: "x" } })).status).toBe(400);
  });

  it("Mac が受け取ると picked になり二度は渡さない → delivered で届いたになる", async () => {
    const { id } = await body(await call("POST", "/phone/requests", {
      body: { tanto_id: "za", text: "文字を大きく", client_id: "c-2" }, now: at(1),
    }));
    let mine = (await body(await call("GET", "/phone/requests?tanto=za"))).requests[0];
    expect(mine).toMatchObject({ id, picked_at: null, delivered_at: null });

    const p1 = await body(await call("GET", "/mac/requests", { now: at(3) }));
    expect(p1.requests).toEqual([{ id, tanto_id: "za", text: "文字を大きく", created_at: at(1).toISOString() }]);
    const p2 = await body(await call("GET", "/mac/requests", { now: at(6) }));
    expect(p2.requests).toEqual([]);
    mine = (await body(await call("GET", "/phone/requests?tanto=za"))).requests[0];
    expect(mine.picked_at).toBe(at(3).toISOString());
    expect(mine.delivered_at).toBeNull();

    expect((await call("POST", `/mac/requests/${id}/delivered`, { now: at(7) })).status).toBe(200);
    mine = (await body(await call("GET", "/phone/requests?tanto=za"))).requests[0];
    expect(mine.delivered_at).toBe(at(7).toISOString());
    // 渡し終えたものは、時間が経っても二度と出さない
    expect((await body(await call("GET", "/mac/requests", { now: at(REOFFER_SECONDS + 60) }))).requests).toEqual([]);
    // Mac の最終接続は受け取りのたびに進む
    expect((await body(await call("GET", "/phone/state"))).mac_seen).toBe(at(REOFFER_SECONDS + 60).toISOString());
  });

  it("受け取ったまま届かない依頼は、しばらくしてもう一度 Mac に渡す（Mac が途中で落ちたとき）", async () => {
    await call("POST", "/phone/requests", { body: { tanto_id: "za", text: "a", client_id: "c-3" }, now: at(0) });
    expect((await body(await call("GET", "/mac/requests", { now: at(1) }))).requests).toHaveLength(1);
    expect((await body(await call("GET", "/mac/requests", { now: at(REOFFER_SECONDS - 5) }))).requests).toHaveLength(0);
    expect((await body(await call("GET", "/mac/requests", { now: at(REOFFER_SECONDS + 5) }))).requests).toHaveLength(1);
  });

  it("知らない依頼の delivered は 404", async () => {
    expect((await call("POST", "/mac/requests/nope/delivered")).status).toBe(404);
  });
});
