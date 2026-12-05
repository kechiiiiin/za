-- 左の一覧のフォルダ（1段だけ・Mac の tanto.json の folder）。NULL ＝ フォルダの外。
-- 並びは ord（Mac がフォルダの並び順に並べて送る）。iPhone は出てくる順にフォルダをまとめる
ALTER TABLE tanto ADD COLUMN folder TEXT;
