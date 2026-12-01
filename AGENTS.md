# エージェント向けの作業規約

## 開発手順：仕様 → Lean で証明 → 実装

状態判定、コマンド生成、寸法の検証など、純粋な関数として切り出せて誤ると印刷結果や完了判定が変わる処理を変更するときは、次の順で進める。

1. 根拠を確認し、`spec/` に Lean の実行可能な仕様を書く
2. 守るべき性質を Lean で証明する（`lake build` が通ること）
3. Rust で実装する
4. 差分テストで Rust と Lean 仕様の一致を確認する

対象範囲、対象外、差分テストの方式、食い違いの扱いは [docs/lean-verification.md](docs/lean-verification.md) に従う。根拠のないプロトコルの値は推測で埋めない。

## テストの実行場所

テストと Lean の検証はローカルで実行する。費用を抑えるため、PR時のテストを GitHub Actions で実行しない。ワークフローを追加したり、ジョブを再実行したりしない。GitHub Actions はタグの push で動くリリース用（`release.yml` と、そこから呼ぶ `build-release.yml`・`verify-install.yml`）だけを残している。
