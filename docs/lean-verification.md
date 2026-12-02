# Lean による仕様検証

作成日: 2026-12-02。AWS の Project C2（AI が Lean で仕様を書き、実コードと挙動を突き合わせてバグを見つける取り組み）を参考に、このリポジトリで同じ考え方を小さく試すための設計。

## 1. 目的

- 状態判定やコマンド生成のように、誤ると実害が出るが実機では再現しにくい処理を、Lean の仕様と突き合わせて検証する。
- 仕様の性質（往復性、範囲外の拒否、エラーから完了へ遷移しないこと等）を Lean で証明する。
- Rust 実装が仕様と一致することを差分テストで確認する。Lean の証明は仕様についての証明であり、Rust コードの正しさは差分テストで担保する。

## 2. 今後の開発手順

対象範囲（§3）に入る変更は、次の順で進める。

1. **仕様を決める**: 根拠（実機観測、`docs/usb-protocol.md`、公式資料）を確認し、`spec/` に Lean の実行可能な仕様（`def`）を書く。根拠のない値は推測で埋めず、未知として仕様に残す。
2. **Lean で性質を証明する**: その変更で守るべき性質を `theorem` として書き、`lake build` で証明を通す。証明が通らなければ仕様を見直す。
3. **実装する**: Rust で実装し、既存のテストを通す。
4. **差分テストで一致を確認する**: §5 の差分テストで、Rust と Lean 仕様の出力が一致することを確認する。

実機の観測で挙動が新たに分かった場合（未知のエラーコードの意味が判明した等）も、観測結果を根拠として 1 から進める。

### 対象外

次の変更はこの手順を必須としない。通常どおりテストと実機確認で扱う。

- USB・Bluetooth・ファイルの I/O、タイムアウト、排他制御。
- CLI の引数解析、JSON 出力の項目名や文言、エラーメッセージ。
- 画像の拡大縮小やディザリングの画質。
- ドキュメント、CI、リリース手順。

迷う場合は、純粋な関数として切り出せて、誤ると印刷結果や完了判定が変わるものを対象に含める。

## 3. 対象とする関数

| 優先 | 関数 | 守る性質の例 |
| --- | --- | --- |
| 1 | `native_usb::validate_runtime_status` | 長さ22かつ先頭22以外、`ER≠0`、`ST>5` をすべて拒否する |
| 1 | `native_usb::CompletionState::observe` | `ST=1/2` を一度も見ずに完了しない。エラーを含む列で完了しない。遷移記録は16件で打ち切り、打ち切りを記録する |
| 1 | `native_usb::validate_preflight` | `ST=0`、`ER=0`、テープコード一致のときだけ通す |
| 1 | `usb_status::decode_status`（`summary` 部分） | `activity` の分類と `experimental_usb_preflight_matches` の条件 |
| 2 | `native_usb::command` | 長さバイト＝データ長＋3、チェックサム＝種別とデータの和の下位8bit |
| 2 | `native_usb::header` / `page_header` | `docs/usb-protocol.md` のバイト列と一致する。余白は幅で頭打ちにする |
| 2 | `native_usb::rows` | 1行40バイト。行バイト列から画素を復元すると元に戻る（上下反転を含む） |
| 2 | `native_usb::execute_job`（送信列と状態確認） | ジョブ環境と最終リセットは1回ずつ。枚数分のページ環境・ラスタ・改ページ。エラー応答の後は送信しない。完了時の送信枚数＝指定枚数 |
| 3 | `native_usb::validate_copies` / `validate_dimensions` | 1〜20枚、幅1〜1417、高さ256だけを受け付ける |
| 3 | `render::width_for_length` / `widths` | mm から dot への換算。仕様側は有理数で書き、丸め方向を明示する |

2026-12-02 の初版で、優先1〜3のすべてについて仕様・証明・差分テストを作った。

### 仕様を実装から独立させる

仕様は実装コードを読まずに書く。根拠にしてよいのは `docs/`、`README.md`、`tests/fixtures/usb/*.json`、`spec/ORACLE.md` だけとする。実装を書き写すと実装のバグも仕様に写るためである。初版の仕様は、`src/` を読まない指示を与えたエージェントが文書だけから書いた。文書が挙動を決めていない箇所は `-- 仮定:` コメントで明示する。

## 4. 構成

```text
spec/
  lakefile.lean
  lean-toolchain          # Lean のバージョンを固定
  Tepra/Status.lean       # 状態応答の仕様と証明
  Tepra/Command.lean      # コマンド生成の仕様と証明（優先2）
  Oracle.lean             # lake exe oracle：JSON Lines を読み、仕様の結果を返す
docs/lean-findings.md     # 食い違いの記録
```

オラクルの入出力は [spec/ORACLE.md](../spec/ORACLE.md) で定める。Rust 側の差分テストは、対象関数が非公開のため各モジュールの子モジュール（`src/native_usb/differential.rs` 等）に置き、`#[ignore]` を付ける。オラクルの起動と比較は `src/oracle_client.rs` が受け持つ。`TEPRA_LEAN_ORACLE` にオラクルのパスを渡して `cargo test --lib -- --ignored differential` で実行する。

## 5. 差分テストの方式

境界付きの全数検査を基本にし、定義域が大きいものだけランダム生成を使う。

| 対象 | 入力 |
| --- | --- |
| `validate_runtime_status` / `validate_preflight` | `ST`×`ER` の 65,536 通りの全組み合わせ。加えて長さ違反、先頭バイト違反、テープコードの全256値 |
| `CompletionState::observe` | `ST` 0〜6 と `ER` 0/非0 からなる長さ6以下の全列。17件以上の遷移を含む列はランダム生成 |
| `command` | データ長 0〜252 と内容を `proptest` で生成 |
| `rows` | 幅1〜8のランダム画素で、開始・終了列の全組み合わせ。幅1417の境界 |
| `execute_job` | 幅1〜16と1024/1025/1417、枚数0〜21、余白4種、ランダムな状態応答列。応答が尽きたら期限切れ |
| `decode_status` | 観測記録の各バイトを全256値に変えたもの、長さ違反、ランダム |
| `widths` | 合計がちょうど1000mmになる0.01mm・0.1mm刻みの全組み合わせ、境界値、ランダムな10進数 |

一致の判定は出力の値で行う。エラーは種別（`device_error`、`printer_busy` 等）だけを比べ、メッセージ文言は比べない。

補助として Kani（Rust 向けの境界付きモデル検査器）で、`rows` の添字計算と `page_header` の型変換がパニック・オーバーフローしないことを確認する。PoC では必須にしない。

## 6. 食い違いの扱い

食い違いが出たら、次のどちらかに分類して `docs/lean-findings.md` に記録する。

- **仕様の誤り**: 根拠の読み違いや書き漏れ。仕様を直して再実行する。
- **実装の誤り**: まず失敗する Rust テストを追加し、それから修正する。1件につき1PRにする。

プロトコルは静的解析と実機観測から得たものなので、根拠自体が不足している場合もある。その場合は推測で決めず、未確認として記録し、必要な実機試験を `docs/usb-validation.md` の未実施項目に加える。

## 7. 実行場所

Lean の検証は PR と main への push のたびに GitHub Actions の `Lean specification` ワークフロー（`.github/workflows/lean-spec.yml`、Ubuntu のランナー）で実行する。対象の処理を変更した PR を出す前に、ローカルでも次を実行して結果を PR に書く。

```sh
(cd spec && lake build)
grep -rnE '\b(sorry|admit)\b' spec --include='*.lean' --exclude-dir=.lake  # 何も出ないこと
TEPRA_LEAN_ORACLE=spec/.lake/build/bin/oracle cargo test --locked --lib -- --ignored differential
```

## 8. 現在の状態

- §3 の全関数について Lean 仕様と性質の証明があり、`lake build` が通る（`sorry` なし）。
- 差分テスト10本（約32万件）が全件一致する。初回の食い違いの分類と対応は [lean-findings.md](lean-findings.md) にある。
- 証明と差分テストは §7 の手順で、ローカルと GitHub Actions の両方で実行する。
- Kani による Rust 側の境界付きモデル検査は未導入。
