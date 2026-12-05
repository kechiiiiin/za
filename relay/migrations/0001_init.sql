-- 座の中継（za-relay）の D1。Mac の座が担当の一覧と会話を写し、iPhone からの依頼を Mac が取りに来る。

-- 担当の一覧と状態（Mac が PUT /mac/state でまとめて上書き）
CREATE TABLE tanto (
  id         TEXT PRIMARY KEY,
  name       TEXT NOT NULL,
  status     TEXT NOT NULL,              -- idle / running / waiting / done / interrupted
  status_at  TEXT,                       -- running: 走り始め・done: 済んだ時刻（ISO8601）
  preview    TEXT NOT NULL DEFAULT '',   -- 最後の一言
  tasks      INTEGER NOT NULL DEFAULT 0, -- 動いているタスクの数
  ord        INTEGER NOT NULL DEFAULT 0, -- Mac の tanto.json の順
  updated_at TEXT NOT NULL
);

-- 担当ごとの会話（Mac が表示用に整えた項目・直近の分）。中身が変わったら rev を進める
CREATE TABLE conv (
  tanto_id   TEXT PRIMARY KEY,
  items_json TEXT NOT NULL,
  rev        INTEGER NOT NULL,
  updated_at TEXT NOT NULL
);

-- iPhone からの依頼。picked_at = Mac が受け取った・delivered_at = Mac が会話に渡した
CREATE TABLE requests (
  id           TEXT PRIMARY KEY,
  client_id    TEXT NOT NULL UNIQUE,     -- iPhone が振る。同じ client_id の二重送信は1件にまとめる
  tanto_id     TEXT NOT NULL,
  text         TEXT NOT NULL,
  created_at   TEXT NOT NULL,
  picked_at    TEXT,
  delivered_at TEXT
);
CREATE INDEX requests_pending ON requests (delivered_at, created_at);
CREATE INDEX requests_tanto ON requests (tanto_id, created_at);

-- 最後に Mac が来た時刻（1行だけ）
CREATE TABLE mac_seen (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  at TEXT NOT NULL
);
