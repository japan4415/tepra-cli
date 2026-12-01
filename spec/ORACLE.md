# オラクルの入出力規約

`lake exe oracle` は標準入力から1行1要求を読み、同じ順で1行1応答を標準出力へ書く。Rust の差分テスト（`TEPRA_LEAN_ORACLE`）はこの規約で Lean 仕様と実装を比べる。この規約は外から見える入出力だけを定め、挙動そのものは Lean 側の仕様（`Tepra/*.lean`）が定める。

## 共通の表記

- トークンは半角スペース1個で区切る。
- `HEX` はバイト列の小文字16進表記。空のバイト列は `-`。
- 数値は10進。`LIST` はカンマ区切りで、空なら `-`。
- `EXIT` は README の終了コード（2: 入力不正、4: 接続等、5: 確認できた機器エラー・テープ不一致、6: 未対応の状態・不正な応答、7: 送信後の結果不明）。
- `PIXELS` は幅 `W`×高さ256 の元画像を行優先（添字 `y*W+x`）で並べた HEX。各画素は `00`（黒）か `ff`（白）。
- `MM` は `-?[0-9]+(\.[0-9]{1,6})?` 形式の10進数（小数は6桁まで）。値は正確な有理数として扱う。実装は長さを1nm単位の整数に直して計算するので、7桁以上の小数は定義域外とする。
- `OP` は1バイトの小文字16進2桁（例: `40`）。
- `completion` と `job` の状態応答の `LIST` では、要素に空のバイト列を使わない（`-` は空のリストを表す）。
- 解析できない要求や定義域外の要求（`rows` で `START≤END≤W` を満たさない等）には `parse_error` を返す。

## 要求と応答

| 要求 | 応答 | 対象 |
| --- | --- | --- |
| `runtime_status HEX` | `ok ST` / `err EXIT` | 送信後に読んだ状態応答の検査 |
| `preflight TAPE HEX` | `ok` / `err EXIT` | 送信前の状態応答の検査。`TAPE` は期待するテープコード（TW、オフセット6） |
| `completion HEX,HEX,...` | `done I TRANS TRUNC` / `err I EXIT` / `pending TRANS TRUNC` | 最終リセット後の完了待ち。応答を先頭から順に与える |
| `status HEX` | `err EXIT` / `ok ACTIVITY ERROR ERRCODE PROFILE MATCH TAPEMM FIELDS` | `tepra status` の解釈 |
| `command OP HEX` | `HEX` | 1コマンドの符号化。`OP` は1バイト |
| `header W MARGIN` | `HEX` | ジョブ環境＋最初のページ環境 |
| `page_header W MARGIN` | `HEX` | ページ環境（L と T） |
| `rows W START END PIXELS` | `HEX` | 元画像の列 `START`〜`END-1` を送るラスタ |
| `job W MARGIN COPIES PIXELS STATUSES` | `OUTCOME SUBMITTED SENDS` | 印刷ジョブ全体 |
| `copies N` | `ok` / `err EXIT` | 枚数の検査 |
| `dimensions W H` | `ok` / `err EXIT` | 送信ラスタ寸法の検査 |
| `widths MM MM` | `ok CW OW` / `err EXIT` | 内容長と右余白（mm）から、内容幅と出力幅（dot）を求める |

### `completion`

- `I` は判断が確定した応答の添字（0始まり）。
- `TRANS` は観測した ST の遷移記録（直前と同じ値は記録しない）の `LIST`。`TRUNC` は記録を打ち切ったかどうか（`0` / `1`）。
- 全応答を与えても完了もエラーも確定しなければ `pending`。

### `status`

- `ACTIVITY`: `idle` / `busy` / `waiting` / `unknown`
- `ERROR`: `none_reported` / `no_tape_cartridge` / `cover_open` / `power_off_cancel` / `unknown_device_error`
- `ERRCODE`: ER の生値（0〜255）
- `PROFILE`: `observed_24mm` / `unknown`
- `MATCH`: 送信前検査の条件と一致するか（`0` / `1`）
- `TAPEMM`: `24` / `null`
- `FIELDS`: `KEY=VALUE` の `LIST`。キーは `docs/usb-protocol.md` の表の順（ST, ER, ER2, EI2, EJ2, TW, TR, TS, T8S, T8O, T8T, PP, RB, WA, VER, RES）。値は10進。

### `job`

- `STATUSES` は機器が順に返す状態応答の `LIST`（各要素 HEX）。使い切った後の状態取得は応答が来ないまま期限切れになる。
- `OUTCOME`: `completed:TRANS:TRUNC` / `err:EXIT` / `pending`（応答待ちのまま期限切れ）。`TRANS` と `TRUNC` は `completion` と同じ表記。
- `SUBMITTED`: ラスタと改ページの送信を終えた枚数。
- `SENDS`: USB の bulk 転送1回ごとの HEX の `LIST`。
