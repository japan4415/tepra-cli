/-
# 状態応答（22 byte）の仕様

根拠:
- `docs/usb-protocol.md`「USB と状態取得の実測」「応答の解析（静的）」「印刷後状態（静的）」
  「実装後の確認結果」
- `docs/usb-validation.md`「ソフトウェアの検証」「カバー開・テープなし」
  「2026-11-11：印刷中の電源ボタン操作」
- `docs/lean-verification.md` §3（優先1の各関数が守る性質）
- `README.md`「エージェント向けの契約」（終了コード）
- `tests/fixtures/usb/*.json`（実機の生応答）

実装（`src/`）は参照していない。
-/

namespace Tepra.Status

/-! ## 終了コード（`README.md`「エージェント向けの契約」の表） -/

/-- 2: 入力・画像・ジョブ不正 -/
def exitInvalidInput : Nat := 2
/-- 5: 確認できた機器エラー・中止・テープ不一致 -/
def exitDeviceError : Nat := 5
/-- 4: 接続・権限・排他・記録ファイル等の問題 -/
def exitConnection : Nat := 4
/-- 6: 未対応機能/機器状態・不正な応答 -/
def exitUnsupported : Nat := 6
/-- 7: 送信後の結果不明。自動再印刷しない -/
def exitResultUnknown : Nat := 7

/-! ## 応答の各フィールド

`docs/usb-protocol.md`「応答の解析（静的）」の表。複数 byte はビッグエンディアン。
-/

/-- 状態応答の長さ。製品情報辞書の `Status Length`（`docs/usb-protocol.md`「応答の解析（静的）」）。 -/
def statusLength : Nat := 22

/-- `i` 番目の byte（範囲外は 0）。範囲外は `frameOk` で先に弾くので値は使われない。 -/
def byteAt (b : List UInt8) (i : Nat) : Nat := (b.getD i 0).toNat

/-- `i` から `n` byte のビッグエンディアン値。 -/
def beAt (b : List UInt8) (i n : Nat) : Nat :=
  (List.range n).foldl (fun acc k => acc * 256 + byteAt b (i + k)) 0

-- 判定に使う値は生 byte（0〜255）。表示用の FIELDS だけは、公式アプリと同じく単一 byte を
-- 符号付き char に変換する（`docs/usb-protocol.md`「単一 byte は符号付き `char` に変換される」、
-- `signedChar`）。ERRCODE は生値。
def st  (b : List UInt8) : Nat := byteAt b 1
def er  (b : List UInt8) : Nat := byteAt b 2
/-- ER2 は ER と同じオフセット 2（`docs/usb-protocol.md` の表「ER、ER2 | 2」）。 -/
def er2 (b : List UInt8) : Nat := byteAt b 2
def ei2 (b : List UInt8) : Nat := byteAt b 4
def ej2 (b : List UInt8) : Nat := byteAt b 5
def tw  (b : List UInt8) : Nat := byteAt b 6
def tr  (b : List UInt8) : Nat := byteAt b 7
def ts  (b : List UInt8) : Nat := byteAt b 8
def t8s (b : List UInt8) : Nat := byteAt b 9
def t8o (b : List UInt8) : Nat := byteAt b 10
def t8t (b : List UInt8) : Nat := byteAt b 11
def pp  (b : List UInt8) : Nat := beAt b 12 2
def rb  (b : List UInt8) : Nat := beAt b 14 4
def wa  (b : List UInt8) : Nat := byteAt b 18
def ver (b : List UInt8) : Nat := byteAt b 19
def res (b : List UInt8) : Nat := beAt b 20 2

/-- 単一 byte の符号付き char としての値（`docs/usb-protocol.md`「応答の解析（静的）」）。 -/
def signedChar (n : Nat) : Int := if n < 128 then (n : Int) else (n : Int) - 256

/-- 形式検査: 長さ22かつ先頭 byte が 22（0x16）。
`docs/lean-verification.md` §3「長さ22かつ先頭22以外…をすべて拒否する」。
実測の応答も先頭が `16`（`docs/usb-protocol.md`「USB と状態取得の実測」）。 -/
def frameOk (b : List UInt8) : Bool :=
  b.length == statusLength && byteAt b 0 == statusLength

theorem frameOk_iff (b : List UInt8) :
    frameOk b = true ↔ b.length = 22 ∧ b[0]? = some 22 := by
  unfold frameOk byteAt statusLength
  cases b with
  | nil => simp
  | cons x xs =>
    simp only [List.length_cons, List.getD_cons_zero, List.getElem?_cons_zero,
      Bool.and_eq_true, beq_iff_eq, Option.some.injEq]
    constructor
    · rintro ⟨h1, h2⟩
      refine ⟨h1, ?_⟩
      exact UInt8.toNat_inj.mp (by simpa using h2)
    · rintro ⟨h1, rfl⟩
      exact ⟨h1, rfl⟩

/-! ## 送信後の状態検査（runtime_status）

根拠: `docs/lean-verification.md` §3 `validate_runtime_status`「長さ22かつ先頭22以外、`ER≠0`、
`ST>5` をすべて拒否する」。`docs/usb-protocol.md`「印刷後状態（静的）」で、印刷中の
`checkStatusForPrinting` は `ER=0` かつ ST=3/4/5 を処理継続とする。ST=0/1/2 は印刷前後に
観測された値（`docs/usb-protocol.md`「実装後の確認結果」）。

終了コード:
- 形式違反 → 7（送信後の結果不明）
- `ER≠0` → 5（確認できた機器エラー）。fixture `hardware-2026-11-11.json` の
  `power_button_during_print`（ST=2, ER=35）が exit_code 5 で、これと整合する。
- `ST>5` → 7（送信後の結果不明）

判断（差分テストの振り分け、`docs/lean-findings.md`）: 送信を始めた後の不正な応答・未知の状態は、
README の 6「不正な応答」ではなく 7「送信後の結果不明」とする。送信後は一部が印字された
可能性があり、README は送信後の失敗を自動再送しない結果不明として扱うため。

仮定: `ER≠0` かつ `ST>5` の応答は、機器がエラーを明示しているので ER を優先して 5 とする。
文書は両方が同時に起きた場合の順位を決めていない。
-/
def runtimeStatus (b : List UInt8) : Except Nat Nat :=
  if frameOk b = false then .error exitResultUnknown
  else if er b ≠ 0 then .error exitDeviceError
  else if st b > 5 then .error exitResultUnknown
  else .ok (st b)

/-- 応答が送信後の状態検査を通る（エラー応答でない）。 -/
def Good (b : List UInt8) : Prop := ∃ s, runtimeStatus b = .ok s

theorem runtimeStatus_ok {b : List UInt8} {s : Nat} (h : runtimeStatus b = .ok s) :
    b.length = 22 ∧ b[0]? = some 22 ∧ er b = 0 ∧ st b = s ∧ s ≤ 5 := by
  unfold runtimeStatus at h
  split at h
  · cases h
  · split at h
    · cases h
    · split at h
      · cases h
      · cases h
        have hf : frameOk b = true := by simpa using ‹¬frameOk b = false›
        have := (frameOk_iff b).mp hf
        exact ⟨this.1, this.2, by omega, rfl, by omega⟩

/-- 逆向き: 形式が正しく `ER=0`・`ST≤5` なら受理する（受理範囲の完全な特徴付け）。 -/
theorem runtimeStatus_ok_iff (b : List UInt8) :
    (∃ s, runtimeStatus b = .ok s) ↔ (frameOk b = true ∧ er b = 0 ∧ st b ≤ 5) := by
  constructor
  · rintro ⟨s, h⟩
    obtain ⟨h1, h2, h3, h4, h5⟩ := runtimeStatus_ok h
    exact ⟨(frameOk_iff b).mpr ⟨h1, h2⟩, h3, h4 ▸ h5⟩
  · rintro ⟨h1, h2, h3⟩
    refine ⟨st b, ?_⟩
    unfold runtimeStatus
    simp [h1, h2]
    omega

/-- `ER≠0` の応答は必ず拒否される。 -/
theorem runtimeStatus_er_ne_zero {b : List UInt8} (h : er b ≠ 0) :
    ∃ e, runtimeStatus b = .error e := by
  unfold runtimeStatus
  by_cases hf : frameOk b = false
  · simp [hf]
  · simp [hf, h]

theorem not_good_of_er {b : List UInt8} (h : er b ≠ 0) : ¬ Good b := by
  rintro ⟨s, hs⟩
  obtain ⟨e, he⟩ := runtimeStatus_er_ne_zero h
  rw [hs] at he
  cases he

/-! ## 送信前検査（preflight）

根拠: `docs/lean-verification.md` §3 `validate_preflight`「`ST=0`、`ER=0`、テープコード一致の
ときだけ通す」。テープコードは TW（オフセット6）。`docs/usb-protocol.md`「応答の解析（静的）」で
TW=5 が24mmテープに対応した。`docs/usb-validation.md`「カバー開・テープなし」で ER=33/6 の
応答は送信前に終了コード5で停止した（fixture `hardware-2026-11-10.json` の
`preflight_failures` も `expected_exit_code: 5`）。

追加で定めた条件: 応答の形式（長さ22・先頭22）と、TW 以外のカートリッジ情報
（TR, TS, T8S, T8O, T8T）が観測記録と一致すること。README「初期USB対応は観測済みの
24mmカートリッジ状態…に限定」。

終了コード:
- 形式違反 → 6
- `ER≠0` → 5
- `ST=1〜5`（`ER=0`）→ 4（本体が他の印刷で使用中。README の 4「排他」に当たる）
- `ST>5`（`ER=0`）→ 6（未対応の状態）
- TW≠TAPE → 5（README の 5「テープ不一致」）
- TW 以外のカートリッジ情報の不一致 → 6（未対応の機器状態）
判定の順序は 形式 → ER → ST → テープ → カートリッジ情報。ST≠0 中のテープ情報は
信頼できないと考え、ST を先に見る。

判断（差分テストの振り分け、`docs/lean-findings.md`）: busy の終了コードとカートリッジ情報の
条件は文書が決めていなかった。実装の選択（4 と、観測記録全体との一致）を仕様として採った。
-/
/-- 24mmテープで観測したカートリッジ情報のうち TW 以外（オフセット7〜11、
`docs/usb-protocol.md` の表の「今回の値」TR=0, TS=5, T8S=0, T8O=0, T8T=1）。 -/
def observedCartridgeRest : List Nat := [0, 5, 0, 0, 1]

def cartridgeRest (b : List UInt8) : List Nat := [tr b, ts b, t8s b, t8o b, t8t b]

def preflight (tape : Nat) (b : List UInt8) : Except Nat Unit :=
  if frameOk b = false then .error exitUnsupported
  else if er b ≠ 0 then .error exitDeviceError
  else if st b > 5 then .error exitUnsupported
  else if st b ≠ 0 then .error exitConnection
  else if tw b ≠ tape then .error exitDeviceError
  else if cartridgeRest b ≠ observedCartridgeRest then .error exitUnsupported
  else .ok ()

theorem preflight_ok {tape : Nat} {b : List UInt8} (h : preflight tape b = .ok ()) :
    b.length = 22 ∧ b[0]? = some 22 ∧ st b = 0 ∧ er b = 0 ∧ tw b = tape ∧
      cartridgeRest b = observedCartridgeRest := by
  unfold preflight at h
  split at h
  · cases h
  · split at h
    · cases h
    · split at h
      · cases h
      · split at h
        · cases h
        · split at h
          · cases h
          · split at h
            · cases h
            · have hf : frameOk b = true := by simpa using ‹¬frameOk b = false›
              have := (frameOk_iff b).mp hf
              rename_i _ hrest
              exact ⟨this.1, this.2, by omega, by omega, by omega, Decidable.of_not_not hrest⟩

theorem preflight_ok_iff (tape : Nat) (b : List UInt8) :
    preflight tape b = .ok () ↔
      (frameOk b = true ∧ st b = 0 ∧ er b = 0 ∧ tw b = tape ∧
        cartridgeRest b = observedCartridgeRest) := by
  constructor
  · intro h
    obtain ⟨h1, h2, h3, h4, h5, h6⟩ := preflight_ok h
    exact ⟨(frameOk_iff b).mpr ⟨h1, h2⟩, h3, h4, h5, h6⟩
  · rintro ⟨h1, h2, h3, h4, h6⟩
    unfold preflight
    simp [h1, h2, h3, h4, h6]

/-- 送信前に本体が busy・待機中なら、機器エラーではなく排他の問題（4）として断る。 -/
theorem preflight_busy {tape : Nat} {b : List UInt8} (hf : frameOk b = true) (her : er b = 0)
    (hst : 1 ≤ st b ∧ st b ≤ 5) : preflight tape b = .error exitConnection := by
  have h1 : ¬ st b > 5 := by omega
  have h2 : st b ≠ 0 := by omega
  unfold preflight
  simp [hf, her, h1, h2]

/-- 送信前検査を通る応答は送信後の検査も通る（ST=0 を返す）。 -/
theorem preflight_ok_runtime {tape : Nat} {b : List UInt8} (h : preflight tape b = .ok ()) :
    runtimeStatus b = .ok 0 := by
  obtain ⟨h1, h2, h3, h4, -, -⟩ := preflight_ok h
  have hf : frameOk b = true := (frameOk_iff b).mpr ⟨h1, h2⟩
  unfold runtimeStatus
  simp [hf, h3, h4]

/-! ## `tepra status` の要約

根拠: `README.md`「このMacからUSB印刷する」（`activity` は idle/busy/waiting/unknown、未知の
原因やテープ品種は推測しない）、`docs/lean-verification.md` §3 `decode_status`、
`docs/usb-validation.md`「カバー開・テープなし」「印刷中の電源ボタン操作」（表示名）。
-/

/-- 24mm テープとして観測された TW の生値（`docs/usb-protocol.md`「応答の解析（静的）」）。 -/
def observed24mmTapeCode : Nat := 5

inductive Activity where
  | idle | busy | waiting | unknown
  deriving DecidableEq, Repr

/-- ST からの分類。
- ST=0 → idle、ST=1/2 → busy（`docs/usb-protocol.md`「印刷後状態（静的）」で 1/2 を印刷中の
  観測フラグとする）
- ST=3/4/5 → waiting（`docs/usb-protocol.md`「実装後の確認結果」「ST=3/4/5を待機扱いに修正」）
- それ以外 → unknown

仮定: activity は ST だけで決め、ER は `ERROR` 側で表す（カバー開 ST=0・ER=33 は
`idle` かつ `cover_open`）。文書は ER≠0 のときの activity を決めていない。 -/
def activity (s : Nat) : Activity :=
  if s = 0 then .idle
  else if s = 1 ∨ s = 2 then .busy
  else if s ≤ 5 then .waiting
  else .unknown

inductive DeviceError where
  | none_reported | no_tape_cartridge | cover_open | power_off_cancel | unknown_device_error
  deriving DecidableEq, Repr

/-- ER の表示名。0x06/0x21/0x23 は実機観測と公式SDKが一致した3コードだけ
（`docs/usb-validation.md`「カバー開・テープなし」「印刷中の電源ボタン操作」）。
他の値は推測せず `unknown_device_error`。 -/
def deviceError (e : Nat) : DeviceError :=
  if e = 0 then .none_reported
  else if e = 0x06 then .no_tape_cartridge
  else if e = 0x21 then .cover_open
  else if e = 0x23 then .power_off_cancel
  else .unknown_device_error

inductive Profile where
  | observed_24mm | unknown
  deriving DecidableEq, Repr

/-- 観測済みカートリッジとの一致。TW=5 に加え、意味が未確認の TR〜T8T も観測記録と
一致することを求める（`docs/usb-protocol.md`「TS 等の意味も未確認」。未確認の値が違う
カートリッジを同じものと推測しない）。ER や ST は条件に含めない。

判断（差分テストの振り分け、`docs/lean-findings.md`）: 初版は TW だけで判定していたが、
送信前検査と同じ「観測記録全体との一致」に揃えた。 -/
def profile (b : List UInt8) : Profile :=
  if tw b = observed24mmTapeCode ∧ cartridgeRest b = observedCartridgeRest then .observed_24mm
  else .unknown

/-- 要約の内容。`fields` は `docs/usb-protocol.md` の表の順。 -/
structure Summary where
  activity : Activity
  error : DeviceError
  errCode : Nat
  profile : Profile
  /-- 送信前検査（テープコード5）を通るか -/
  preflightMatches : Bool
  /-- 24 または null -/
  tapeMm : Option Nat
  fields : List (String × Int)
  deriving Repr

/-- 表示用の各フィールド。単一 byte は符号付き char、複数 byte は符号なしビッグエンディアン。 -/
def fields (b : List UInt8) : List (String × Int) :=
  let c := signedChar
  [("ST", c (st b)), ("ER", c (er b)), ("ER2", c (er2 b)), ("EI2", c (ei2 b)), ("EJ2", c (ej2 b)),
   ("TW", c (tw b)), ("TR", c (tr b)), ("TS", c (ts b)), ("T8S", c (t8s b)), ("T8O", c (t8o b)),
   ("T8T", c (t8t b)), ("PP", pp b), ("RB", rb b), ("WA", c (wa b)), ("VER", c (ver b)),
   ("RES", res b)]

/-- 送信前検査を通るか（Bool 版）。 -/
def preflightOk (tape : Nat) (b : List UInt8) : Bool :=
  match preflight tape b with
  | .ok _ => true
  | .error _ => false

theorem preflightOk_iff (tape : Nat) (b : List UInt8) :
    preflightOk tape b = true ↔ preflight tape b = .ok () := by
  unfold preflightOk
  split <;> rename_i h <;> simp [h]

/-- `tepra status` の解釈。形式違反の応答は 6（不正な応答）。 -/
def status (b : List UInt8) : Except Nat Summary :=
  if frameOk b = false then .error exitUnsupported
  else .ok {
    activity := activity (st b)
    error := deviceError (er b)
    errCode := er b
    profile := profile b
    -- `experimental_usb_preflight_matches` は送信前検査の条件との一致（README）。
    preflightMatches := preflightOk observed24mmTapeCode b
    -- テープ幅は TW=5 のときだけ 24、それ以外は null（`docs/usb-protocol.md`「raw TW=5 と
    -- 24 mmが対応する」。他の値は推測しない）。
    tapeMm := if tw b = observed24mmTapeCode then some 24 else none
    fields := fields b }

theorem status_match_iff {b : List UInt8} {sum : Summary} (h : status b = .ok sum) :
    sum.preflightMatches = true ↔ preflight 5 b = .ok () := by
  unfold status at h
  split at h
  · cases h
  · cases h
    exact preflightOk_iff 5 b

/-- 一致するなら activity は idle、error は none_reported、profile は observed_24mm。 -/
theorem status_match_consistent {b : List UInt8} {sum : Summary} (h : status b = .ok sum)
    (hm : sum.preflightMatches = true) :
    sum.activity = .idle ∧ sum.error = .none_reported ∧ sum.profile = .observed_24mm ∧
      sum.tapeMm = some 24 := by
  have hp := (status_match_iff h).mp hm
  obtain ⟨-, -, hst, her, htw, hrest⟩ := preflight_ok hp
  unfold status at h
  split at h
  · cases h
  · cases h
    simp [activity, deviceError, profile, hst, her, htw, hrest, observed24mmTapeCode]

/-! ## 完了待ち（completion）

根拠: `docs/usb-protocol.md`「印刷後状態（静的）」:
- ST が 1 または 2 になったことを記録し、その後 `ST=0` かつ `ER=0` で成功。
- `ST=3/4/5`・`ER=0` は待機するが、1/2 観測フラグは立てない。
- 最初から `ST=0, ER=0` のみなら完了としない。
`docs/usb-validation.md`「ソフトウェアの検証」: 完了待ちに入る前の busy は根拠にしない。
`docs/lean-verification.md` §3 `CompletionState::observe`: エラーを含む列で完了しない。
遷移記録は16件で打ち切り、打ち切りを記録する。

仮定: 完了待ち中の各応答は送信後の状態検査（`runtimeStatus`）と同じ基準で判定する。
形式違反・ST>5 は 6、ER≠0 は 5 で即座に確定する。`docs/usb-protocol.md` は
「中止・エラーなどの別分岐」の詳細を定めていないため、送信後の検査と揃えた。
-/

/-- 遷移記録の上限（`docs/lean-verification.md` §3）。 -/
def maxTransitions : Nat := 16

/-- ST の遷移記録。直前と同じ値は記録しない。 -/
structure Trace where
  trans : List Nat
  trunc : Bool
  deriving DecidableEq, Repr

def Trace.empty : Trace := ⟨[], false⟩

/-- 1つの ST を記録する。直前（記録の末尾）と同じなら何もしない。記録が16件に達していて
新しい値なら記録せず、打ち切りフラグを立てる。

仮定: 打ち切り後も「直前」は記録の末尾と比べる。打ち切りフラグは一度立つと消えないので、
「最後に観測した値」と比べる定義と外から見える差はない。 -/
def Trace.push (t : Trace) (s : Nat) : Trace :=
  if t.trans.getLast? = some s then t
  else if t.trans.length < maxTransitions then { t with trans := t.trans ++ [s] }
  else { t with trunc := true }

inductive Completion where
  /-- `i` 番目（0始まり）の応答で完了が確定した -/
  | done (i : Nat) (t : Trace)
  /-- `i` 番目の応答でエラーが確定した -/
  | err (i : Nat) (exit : Nat)
  /-- 応答が尽きても確定しなかった -/
  | pending (t : Trace)
  deriving DecidableEq, Repr

/-- `busy`: 完了待ちの中で ST=1/2 を観測済みか。`i`: 次の応答の添字。 -/
def completionFrom (busy : Bool) (t : Trace) (i : Nat) : List (List UInt8) → Completion
  | [] => .pending t
  | b :: bs =>
    match runtimeStatus b with
    | .error e => .err i e
    | .ok s =>
      let t' := t.push s
      let busy' := busy || s == 1 || s == 2
      if s == 0 && busy' then .done i t' else completionFrom busy' t' (i + 1) bs

/-- 最終リセット後の完了待ち。busy の観測と遷移記録は空から始める。 -/
def completion (rs : List (List UInt8)) : Completion :=
  completionFrom false Trace.empty 0 rs

/-! ### 完了待ちの性質 -/

/-- 完了が確定したとき: その応答は ST=0 で受理され、それ以前の応答はすべて受理され、
（開始時に busy でなければ）それより前に ST=1/2 の応答がある。 -/
theorem completionFrom_done :
    ∀ (rs : List (List UInt8)) (busy : Bool) (t : Trace) (i0 i : Nat) (t' : Trace),
    completionFrom busy t i0 rs = .done i t' →
    i0 ≤ i ∧ (∃ b, rs[i - i0]? = some b ∧ runtimeStatus b = .ok 0) ∧
    (∀ j c, j ≤ i - i0 → rs[j]? = some c → Good c) ∧
    (busy = true ∨ ∃ j c, j < i - i0 ∧ rs[j]? = some c ∧ (st c = 1 ∨ st c = 2)) := by
  intro rs
  induction rs with
  | nil => intro busy t i0 i t' h; simp [completionFrom] at h
  | cons b bs ih =>
    intro busy t i0 i t' h
    simp only [completionFrom] at h
    split at h
    · cases h
    · rename_i s hs
      split at h
      · -- 完了がこの応答で確定
        cases h
        rename_i hdone
        simp only [Bool.and_eq_true, beq_iff_eq, Bool.or_eq_true] at hdone
        obtain ⟨hs0, hb⟩ := hdone
        subst hs0
        refine ⟨Nat.le_refl _, ⟨b, by simp, hs⟩, ?_, ?_⟩
        · intro j c hj hc
          have : j = 0 := by omega
          subst this
          simp at hc
          subst hc
          exact ⟨0, hs⟩
        · rcases hb with (hb | hb) | hb
          · exact Or.inl hb
          · simp at hb
          · simp at hb
      · obtain ⟨hle, ⟨b', hb', hok⟩, hgood, hbusy⟩ := ih _ _ _ _ _ h
        have hidx : i - i0 = (i - (i0 + 1)) + 1 := by omega
        refine ⟨by omega, ⟨b', ?_, hok⟩, ?_, ?_⟩
        · rw [hidx]; simpa using hb'
        · intro j c hj hc
          cases j with
          | zero => simp at hc; subst hc; exact ⟨s, hs⟩
          | succ j =>
            exact hgood j c (by omega) (by simpa using hc)
        · rcases hbusy with hb | ⟨j, c, hj, hc, hst⟩
          · simp only [Bool.or_eq_true, beq_iff_eq] at hb
            rcases hb with (hb | hb) | hb
            · exact Or.inl hb
            · right
              obtain ⟨-, -, -, hst, -⟩ := runtimeStatus_ok hs
              exact ⟨0, b, by omega, by simp, Or.inl (hst.trans hb)⟩
            · right
              obtain ⟨-, -, -, hst, -⟩ := runtimeStatus_ok hs
              exact ⟨0, b, by omega, by simp, Or.inr (hst.trans hb)⟩
          · exact Or.inr ⟨j + 1, c, by omega, by simpa using hc, hst⟩

/-- **完了の正しさ**: `done i` なら、`i` 番目の応答は形式が正しく ST=0・ER=0 で、
それより前に ST=1/2 の応答があり、`i` 番目までにエラー応答はない。 -/
theorem completion_done {rs : List (List UInt8)} {i : Nat} {t : Trace}
    (h : completion rs = .done i t) :
    (∃ b, rs[i]? = some b ∧ b.length = 22 ∧ b[0]? = some 22 ∧ st b = 0 ∧ er b = 0) ∧
    (∃ j c, j < i ∧ rs[j]? = some c ∧ (st c = 1 ∨ st c = 2)) ∧
    (∀ j c, j ≤ i → rs[j]? = some c → Good c ∧ er c = 0) := by
  obtain ⟨-, ⟨b, hb, hok⟩, hgood, hbusy⟩ := completionFrom_done rs _ _ _ _ _ h
  simp only [Nat.sub_zero] at hb hgood hbusy
  obtain ⟨h1, h2, h3, h4, -⟩ := runtimeStatus_ok hok
  refine ⟨⟨b, hb, h1, h2, h4, h3⟩, ?_, ?_⟩
  · rcases hbusy with hb | hb
    · cases hb
    · exact hb
  · intro j c hj hc
    obtain ⟨s, hs⟩ := hgood j c hj hc
    exact ⟨⟨s, hs⟩, (runtimeStatus_ok hs).2.2.1⟩

/-- ST=1/2 を含まない列は完了にならない。 -/
theorem completion_not_done_without_busy {rs : List (List UInt8)}
    (h : ∀ c ∈ rs, st c ≠ 1 ∧ st c ≠ 2) : ∀ i t, completion rs ≠ .done i t := by
  intro i t hd
  obtain ⟨-, ⟨j, c, -, hc, hst⟩, -⟩ := completion_done hd
  have hmem : c ∈ rs := List.mem_of_getElem? hc
  have := h c hmem
  omega

/-- エラー応答（例: ER≠0）を含む列は、そのエラーより後で完了にならない。 -/
theorem completion_done_before_error {rs : List (List UInt8)} {i j : Nat} {t : Trace}
    {c : List UInt8} (h : completion rs = .done i t) (hc : rs[j]? = some c) (he : er c ≠ 0) :
    i < j := by
  obtain ⟨-, -, hall⟩ := completion_done h
  rcases Nat.lt_or_ge i j with hij | hij
  · exact hij
  · exact absurd (hall j c hij hc).2 he

/-! ### 遷移記録の性質 -/

/-- 隣り合う要素が等しくない。 -/
def NoAdjDup : List Nat → Prop
  | a :: b :: rest => a ≠ b ∧ NoAdjDup (b :: rest)
  | _ => True

theorem NoAdjDup.append_single :
    ∀ (l : List Nat) (s : Nat), NoAdjDup l → l.getLast? ≠ some s → NoAdjDup (l ++ [s])
  | [], _, _, _ => trivial
  | [a], s, _, hl => by
    simp only [List.getLast?_singleton, ne_eq, Option.some.injEq] at hl
    simp [NoAdjDup, hl]
  | a :: b :: rest, s, ⟨hab, hrest⟩, hl => by
    have hl' : (b :: rest).getLast? ≠ some s := by
      simpa [List.getLast?_cons_cons] using hl
    exact ⟨hab, NoAdjDup.append_single (b :: rest) s hrest hl'⟩

/-- 遷移記録の不変条件: 連続する同じ値がなく、16件以下。 -/
def Trace.Inv (t : Trace) : Prop := NoAdjDup t.trans ∧ t.trans.length ≤ maxTransitions

theorem Trace.empty_inv : Trace.empty.Inv := by
  simp [Trace.Inv, Trace.empty, NoAdjDup, maxTransitions]

theorem Trace.push_inv {t : Trace} (s : Nat) (h : t.Inv) : (t.push s).Inv := by
  unfold Trace.push
  split
  · exact h
  · split
    · rename_i hne hlt
      exact ⟨NoAdjDup.append_single _ _ h.1 hne, by simp; omega⟩
    · exact h

/-- 打ち切りフラグは一度立つと消えない。 -/
theorem Trace.push_trunc {t : Trace} (s : Nat) (h : t.trunc = true) : (t.push s).trunc = true := by
  unfold Trace.push
  split
  · exact h
  · split <;> simp [h]

/-- 記録が16件未満で新しい値なら必ず記録される（打ち切りは16件到達後だけ）。 -/
theorem Trace.push_records {t : Trace} {s : Nat} (hne : t.trans.getLast? ≠ some s)
    (hlt : t.trans.length < maxTransitions) : (t.push s).trans = t.trans ++ [s] := by
  unfold Trace.push
  simp [hne, hlt]

theorem completionFrom_inv :
    ∀ (rs : List (List UInt8)) (busy : Bool) (t : Trace) (i0 : Nat), t.Inv →
    (∀ i t', completionFrom busy t i0 rs = .done i t' → t'.Inv) ∧
    (∀ t', completionFrom busy t i0 rs = .pending t' → t'.Inv) := by
  intro rs
  induction rs with
  | nil =>
    intro busy t i0 h
    refine ⟨fun i t' h' => by simp [completionFrom] at h', fun t' h' => ?_⟩
    simp only [completionFrom, Completion.pending.injEq] at h'
    exact h' ▸ h
  | cons b bs ih =>
    intro busy t i0 h
    have hp := Trace.push_inv (t := t)
    constructor
    · intro i t' h'
      simp only [completionFrom] at h'
      split at h'
      · cases h'
      · rename_i s _
        split at h'
        · cases h'; exact hp s h
        · exact (ih _ _ _ (hp s h)).1 i t' h'
    · intro t' h'
      simp only [completionFrom] at h'
      split at h'
      · cases h'
      · rename_i s _
        split at h'
        · cases h'
        · exact (ih _ _ _ (hp s h)).2 t' h'

/-- **遷移記録**: 完了時の記録に同じ値の連続はなく、16件以下。 -/
theorem completion_done_trace_inv {rs : List (List UInt8)} {i : Nat} {t : Trace}
    (h : completion rs = .done i t) : t.Inv :=
  (completionFrom_inv rs false Trace.empty 0 Trace.empty_inv).1 i t h

/-- 未確定時の記録も同様。 -/
theorem completion_pending_trace_inv {rs : List (List UInt8)} {t : Trace}
    (h : completion rs = .pending t) : t.Inv :=
  (completionFrom_inv rs false Trace.empty 0 Trace.empty_inv).2 t h

/-! ### 完了待ちが消費した応答の性質（`Job` で使う） -/

theorem completionFrom_err :
    ∀ (rs : List (List UInt8)) (busy : Bool) (t : Trace) (i0 i e : Nat),
    completionFrom busy t i0 rs = .err i e →
    i0 ≤ i ∧ i - i0 < rs.length ∧ (∀ j c, j < i - i0 → rs[j]? = some c → Good c) := by
  intro rs
  induction rs with
  | nil => intro busy t i0 i e h; simp [completionFrom] at h
  | cons b bs ih =>
    intro busy t i0 i e h
    simp only [completionFrom] at h
    split at h
    · cases h; simp
    · rename_i s hs
      split at h
      · cases h
      · obtain ⟨hle, hlt, hgood⟩ := ih _ _ _ _ _ h
        refine ⟨by omega, by simp; omega, ?_⟩
        intro j c hj hc
        cases j with
        | zero => simp at hc; subst hc; exact ⟨s, hs⟩
        | succ j => exact hgood j c (by omega) (by simpa using hc)

theorem completionFrom_pending :
    ∀ (rs : List (List UInt8)) (busy : Bool) (t : Trace) (i0 : Nat) (t' : Trace),
    completionFrom busy t i0 rs = .pending t' → ∀ c ∈ rs, Good c := by
  intro rs
  induction rs with
  | nil => intro _ _ _ _ _ c hc; cases hc
  | cons b bs ih =>
    intro busy t i0 t' h c hc
    simp only [completionFrom] at h
    split at h
    · cases h
    · rename_i s hs
      split at h
      · cases h
      · rcases List.mem_cons.mp hc with rfl | hc
        · exact ⟨s, hs⟩
        · exact ih _ _ _ _ h c hc

theorem completionFrom_done_lt :
    ∀ (rs : List (List UInt8)) (busy : Bool) (t : Trace) (i0 i : Nat) (t' : Trace),
    completionFrom busy t i0 rs = .done i t' → i - i0 < rs.length := by
  intro rs busy t i0 i t' h
  obtain ⟨-, ⟨b, hb, -⟩, -⟩ := completionFrom_done rs busy t i0 i t' h
  exact (List.getElem?_eq_some_iff.mp hb).1

/-! ### 実機記録との照合（fixture） -/

/-- 実機の通常時の22 byte（`docs/usb-protocol.md`「USB と状態取得の実測」）。 -/
def observedIdle : List UInt8 :=
  [0x16, 0, 0, 0, 0, 0, 5, 0, 5, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0]

/-- ST だけを差し替えた応答（中間応答は採取されていないので合成）。 -/
def withSt (s : UInt8) : List UInt8 := observedIdle.set 1 s

example : preflight 5 observedIdle = .ok () := by rfl
example : runtimeStatus observedIdle = .ok 0 := by rfl
/-- カバー開（`hardware-2026-11-10.json` の preflight_failures[0]、期待終了コード5）。 -/
example : preflight 5 [22,0,33,0,128,0,255,0,5,0,0,1,0,0,0,0,0,0,0,1,0,0] = .error 5 := by rfl
/-- テープなし（同 preflight_failures[1]、期待終了コード5）。 -/
example : preflight 5 [22,0,6,0,0,0,0,0,40,0,49,1,0,0,0,0,0,0,0,1,0,0] = .error 5 := by rfl
/-- 印刷中の電源ボタン（`hardware-2026-11-11.json`、raster 中、終了コード5）。 -/
example : runtimeStatus [22,2,35,0,32,0,5,0,5,0,0,1,0,0,0,0,0,0,0,1,0,0] = .error 5 := by rfl
/-- 完了時の遷移 `[2,5,0]`（`hardware-2026-11-10.json`）。 -/
example : completion [withSt 2, withSt 5, withSt 0] = .done 2 ⟨[2, 5, 0], false⟩ := by decide
/-- idle だけでは完了しない（`docs/usb-validation.md`「idleのみ…では期限切れになる」）。 -/
example : completion [withSt 0, withSt 0] = .pending ⟨[0], false⟩ := by decide
/-- ST=3/4/5 だけでも完了しない。 -/
example : completion [withSt 5, withSt 0] = .pending ⟨[5, 0], false⟩ := by decide

end Tepra.Status
