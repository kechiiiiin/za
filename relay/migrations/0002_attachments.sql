-- iPhone の依頼に添えた写真（JPEG）。1枚ごとに1行・中身は base64 の文字（D1 の1行 2MB に収まるよう中継が1枚の大きさを抑える）。
-- Mac が依頼を会話に渡した（delivered）ら消す。依頼が消えた後に残った分も、Mac が依頼を取りに来るたびに掃除する。
CREATE TABLE attachments (
  id          TEXT PRIMARY KEY,
  request_id  TEXT NOT NULL,
  idx         INTEGER NOT NULL,         -- 依頼の中の順（0 から）
  mime        TEXT NOT NULL,            -- image/jpeg
  data_b64    TEXT NOT NULL,
  bytes       INTEGER NOT NULL,         -- 元の大きさ（バイト）
  created_at  TEXT NOT NULL
);
CREATE INDEX attachments_request ON attachments (request_id, idx);

-- 依頼に添えた写真の枚数（写真の行を消した後も、iPhone の「送った依頼」に枚数を出せるように）
ALTER TABLE requests ADD COLUMN attachments INTEGER NOT NULL DEFAULT 0;
