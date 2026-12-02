/-
# 枚数・送信ラスタ寸法・mm→dot 換算の仕様

根拠:
- `docs/lean-verification.md` §3（`validate_copies` / `validate_dimensions`:
  「1〜20枚、幅1〜1417、高さ256だけを受け付ける」、`width_for_length` / `widths`:
  「仕様側は有理数で書き、丸め方向を明示する」）
- `README.md`「このMacからUSB印刷する」（1〜20枚、1417dot、余白は有限の非負値、
  内容長と余白の合計は1000mm以下、内容長と余白はそれぞれドットへ丸める、
  `--content-length-mm 50 --padding-right-mm 1` なら 723×256）
- `docs/design.md` §5（換算は `round(mm × 360 / 25.4)`、50mm は 709 dot）
- `tests/fixtures/usb/*.json`（10mm→142、10mm+1mm→156、50→709、75→1063、100→1417）

実装（`src/`）は参照していない。
-/

namespace Tepra.Dimensions

/-- 2: 入力不正（`README.md`「エージェント向けの契約」）。 -/
def exitInvalidInput : Nat := 2

/-! ## 枚数（copies） -/

/-- CLI の上限（`README.md`「20枚はCLIの初期上限」）。 -/
def maxCopies : Nat := 20

/-- 仮定: 範囲外の枚数は入力不正として終了コード2。文書は終了コードを明記していないが、
README の 2「入力・画像・ジョブ不正」に当たる。 -/
def copies (n : Int) : Except Nat Unit :=
  if 1 ≤ n ∧ n ≤ (maxCopies : Int) then .ok () else .error exitInvalidInput

theorem copies_ok_iff (n : Int) : copies n = .ok () ↔ 1 ≤ n ∧ n ≤ 20 := by
  unfold copies maxCopies
  by_cases h : 1 ≤ n ∧ n ≤ 20 <;> simp [h]

theorem copies_err (n : Int) (h : ¬ (1 ≤ n ∧ n ≤ 20)) : copies n = .error 2 := by
  unfold copies maxCopies exitInvalidInput
  simp at h ⊢
  omega

/-! ## 送信ラスタ寸法（dimensions） -/

/-- 1枚あたり追加余白込みのラスタ幅上限（100mm 相当）（`README.md`）。 -/
def maxRasterWidth : Nat := 1417
/-- ヘッド方向の画素数（`docs/usb-protocol.md`「応答の解析（静的）」、公式製品仕様 256 dot）。 -/
def rasterHeight : Nat := 256

/-- 仮定: 範囲外は入力不正として終了コード2（README「USB印刷では上記のラスタ幅上限に収めます」）。 -/
def dimensions (w h : Int) : Except Nat Unit :=
  if 1 ≤ w ∧ w ≤ (maxRasterWidth : Int) ∧ h = (rasterHeight : Int) then .ok ()
  else .error exitInvalidInput

theorem dimensions_ok_iff (w h : Int) :
    dimensions w h = .ok () ↔ 1 ≤ w ∧ w ≤ 1417 ∧ h = 256 := by
  unfold dimensions maxRasterWidth rasterHeight
  by_cases hc : 1 ≤ w ∧ w ≤ 1417 ∧ h = 256 <;> simp [hc]

theorem dimensions_err (w h : Int) (hc : ¬ (1 ≤ w ∧ w ≤ 1417 ∧ h = 256)) :
    dimensions w h = .error 2 := by
  unfold dimensions maxRasterWidth rasterHeight exitInvalidInput
  have hc' : ¬ ((1 : Int) ≤ w ∧ w ≤ ((1417 : Nat) : Int) ∧ h = ((256 : Nat) : Int)) := by
    simpa using hc
  simp only [hc', ite_false]

/-! ## mm → dot（widths）

ORACLE.md の `MM` は `-?[0-9]+(\.[0-9]+)?` 形式の10進数で、正確な有理数として扱う。
ここでは `num / 10^scale`（符号付き）として表す。

360 dpi なので dot = mm × 360 / 25.4 = mm × 1800 / 127。
-/

/-- 10進数 `(-1)^neg × num / 10^scale`。 -/
structure Decimal where
  neg : Bool
  num : Nat
  scale : Nat
  deriving DecidableEq, Repr

/-- 値が負（`-0` は 0 として扱い負ではない）。 -/
def Decimal.isNeg (d : Decimal) : Bool := d.neg && d.num != 0

def digitVal? (c : Char) : Option Nat :=
  if '0' ≤ c ∧ c ≤ '9' then some (c.toNat - '0'.toNat) else none

def parseDigits (cs : List Char) : Option Nat :=
  if cs.isEmpty then none
  else cs.foldlM (fun acc c => (digitVal? c).map (acc * 10 + ·)) 0

/-- `-?[0-9]+(\.[0-9]+)?` の解析。 -/
def Decimal.parse (s : String) : Option Decimal :=
  let cs := s.toList
  let (neg, rest) := match cs with
    | '-' :: r => (true, r)
    | r => (false, r)
  match rest.span (· != '.') with
  | (ip, []) => do
    let i ← parseDigits ip
    pure ⟨neg, i, 0⟩
  | (ip, _ :: fp) => do
    let i ← parseDigits ip
    let f ← parseDigits fp
    pure ⟨neg, i * 10 ^ fp.length + f, fp.length⟩

/-- dot 換算の分子・分母: num × 1800 / (127 × 10^scale)。 -/
def dotsNumer (d : Decimal) : Nat := d.num * 1800
def dotsDenom (d : Decimal) : Nat := 127 * 10 ^ d.scale

/-- 四捨五入（ちょうど .5 は切り上げ）。非負の値に対しては「0から遠い方へ」と同じ。 -/
def roundHalfUp (a b : Nat) : Nat := (2 * a + b) / (2 * b)
/-- 比較用: ちょうど .5 を切り捨てる丸め。 -/
def roundHalfDown (a b : Nat) : Nat := (2 * a + b - 1) / (2 * b)

/-- mm → dot。
仮定: ちょうど .5 は切り上げる。`docs/design.md` §5 は `round(mm × 360 / 25.4)` とだけ書き、
.5 の扱いを決めていない。一般的な `round`（0から遠い方へ）に合わせた。
下の `mmToDots_no_tie` のとおり小数3桁以下では .5 は生じないが、4桁では生じる
（`mmToDots_tie_example`: 0.3175mm = 4.5 dot）。 -/
def mmToDots (d : Decimal) : Nat := roundHalfUp (dotsNumer d) (dotsDenom d)

/-- 2つの非負の10進数の和が `limit` mm 以下。 -/
def sumWithin (c p : Decimal) (limit : Nat) : Bool :=
  decide (c.num * 10 ^ p.scale + p.num * 10 ^ c.scale ≤ limit * 10 ^ (c.scale + p.scale))

/-- 内容長と余白の合計の上限（`README.md`「内容長と余白の合計は1000mm以下」）。 -/
def maxTotalMm : Nat := 1000

/-- 内容長 `c` と右余白 `p` から、内容幅 CW と出力幅 OW（dot）。
- 余白は有限の非負値（README）。
  仮定: 内容長も非負を要求し、さらに CW≥1（内容のないラスタは作れない）とする。
- 合計は1000mm以下（README）。比較は正確な有理数で行う。
- 内容長と余白はそれぞれドットへ丸め、OW = CW + PW（README「それぞれドットへ丸めます」、
  50mm+1mm → 723 の例）。
- 仮定: 1417dot の上限は USB 印刷の検査（`dimensions`）で扱い、ここでは課さない
  （README は 1000mm を render の制限、1417dot を USB 印刷の制限として書き分けている）。
- 違反はすべて終了コード2。 -/
def widths (c p : Decimal) : Except Nat (Nat × Nat) :=
  if c.isNeg || p.isNeg then .error exitInvalidInput
  else if !(sumWithin c p maxTotalMm) then .error exitInvalidInput
  else
    let cw := mmToDots c
    if cw = 0 then .error exitInvalidInput else .ok (cw, cw + mmToDots p)

theorem widths_ok {c p : Decimal} {cw ow : Nat} (h : widths c p = .ok (cw, ow)) :
    1 ≤ cw ∧ cw ≤ ow ∧ cw = mmToDots c ∧ ow = cw + mmToDots p := by
  unfold widths at h
  split at h
  · cases h
  · split at h
    · cases h
    · simp only at h
      split at h
      · cases h
      · rename_i hcw
        simp only [Except.ok.injEq, Prod.mk.injEq] at h
        obtain ⟨rfl, rfl⟩ := h
        exact ⟨by omega, by omega, rfl, rfl⟩

theorem widths_ok_iff (c p : Decimal) :
    (∃ cw ow, widths c p = .ok (cw, ow)) ↔
      (c.isNeg = false ∧ p.isNeg = false ∧ sumWithin c p 1000 = true ∧ 1 ≤ mmToDots c) := by
  constructor
  · rintro ⟨cw, ow, h⟩
    have hok := widths_ok h
    unfold widths at h
    split at h
    · cases h
    · rename_i h1
      split at h
      · cases h
      · rename_i h2
        simp only [Bool.or_eq_true, not_or, Bool.not_eq_true] at h1
        simp only [Bool.not_eq_true'] at h2
        exact ⟨by simpa using h1.1, by simpa using h1.2, by simpa [maxTotalMm] using h2,
          hok.2.2.1 ▸ hok.1⟩
  · rintro ⟨h1, h2, h3, h4⟩
    refine ⟨mmToDots c, mmToDots c + mmToDots p, ?_⟩
    unfold widths
    simp [h1, h2, maxTotalMm, h3]
    omega

/-- 丸めの正しさ: 結果と正確な値の差は 1/2 以下（`b>0`）。 -/
theorem roundHalfUp_spec (a b : Nat) (hb : 0 < b) :
    2 * b * roundHalfUp a b ≤ 2 * a + b ∧ 2 * a + b < 2 * b * (roundHalfUp a b + 1) := by
  unfold roundHalfUp
  constructor
  · have := Nat.div_mul_le_self (2 * a + b) (2 * b)
    rw [Nat.mul_comm] at this; exact this
  · exact Nat.lt_mul_div_succ _ (by omega)

/-- **丸めの選択が結果に影響しない**: 小数3桁以下の10進数では mm→dot の換算でちょうど .5 の
端数が生じないので、.5 を切り上げても切り捨てても同じ結果になる。 -/
theorem mmToDots_no_tie (d : Decimal) (h : d.scale ≤ 3) :
    roundHalfUp (dotsNumer d) (dotsDenom d) = roundHalfDown (dotsNumer d) (dotsDenom d) := by
  unfold roundHalfUp roundHalfDown dotsNumer dotsDenom
  generalize d.num = n
  rcases (show d.scale = 0 ∨ d.scale = 1 ∨ d.scale = 2 ∨ d.scale = 3 by omega)
    with h | h | h | h <;> rw [h] <;> simp <;> omega

/-- **反例**: 小数4桁では .5 が生じる。0.3175mm（= 1/80 inch）は正確に 4.5 dot。
したがって「10進数入力では .5 の端数が生じない」は一般には成り立たず、丸め方の選択が
結果を変える（切り上げ 5、切り捨て 4）。 -/
theorem mmToDots_tie_example :
    let d : Decimal := ⟨false, 3175, 4⟩
    2 * dotsNumer d = 9 * dotsDenom d ∧
      roundHalfUp (dotsNumer d) (dotsDenom d) = 5 ∧
      roundHalfDown (dotsNumer d) (dotsDenom d) = 4 := by
  decide

/-! ### 実装の計算方法の正しさ

浮動小数点の `mm × 360 / 25.4` を丸めると、ちょうど .5 dot になる長さ（0.3175mm の奇数倍）で
誤差により切り上げと切り捨てが入力ごとに変わる（`docs/lean-findings.md`）。実装は mm を
1nm（10^-6 mm）単位の整数に直し、整数演算で丸める。次の定理は、小数6桁以下の入力では
その計算が仕様の `mmToDots` と一致することを示す。 -/

/-- 1nm 単位の長さから dot への換算（ちょうど .5 は切り上げ）。
dot = nm × 360 / 25,400,000 なので、四捨五入は (2 × nm × 360 + 25,400,000) / 50,800,000。 -/
def dotsFromNanometres (nm : Nat) : Nat := (nm * 720 + 25400000) / 50800000

theorem mmToDots_eq_nanometres (d : Decimal) (h : d.scale ≤ 6) :
    mmToDots d = dotsFromNanometres (d.num * 10 ^ (6 - d.scale)) := by
  unfold mmToDots roundHalfUp dotsNumer dotsDenom dotsFromNanometres
  generalize d.num = n
  rcases (show d.scale = 0 ∨ d.scale = 1 ∨ d.scale = 2 ∨ d.scale = 3 ∨ d.scale = 4 ∨
      d.scale = 5 ∨ d.scale = 6 by omega)
    with h | h | h | h | h | h | h <;> rw [h] <;> simp <;> omega

/-- 1nm 単位の整数で比べた合計の上限は、仕様の正確な比較 `sumWithin` と一致する（小数6桁以下）。 -/
theorem sumWithin_eq_nanometres (c p : Decimal) (hc : c.scale ≤ 6) (hp : p.scale ≤ 6) :
    sumWithin c p maxTotalMm =
      decide (c.num * 10 ^ (6 - c.scale) + p.num * 10 ^ (6 - p.scale) ≤ 1000000000) := by
  unfold sumWithin maxTotalMm
  generalize c.num = a
  generalize p.num = b
  rcases (show c.scale = 0 ∨ c.scale = 1 ∨ c.scale = 2 ∨ c.scale = 3 ∨ c.scale = 4 ∨
      c.scale = 5 ∨ c.scale = 6 by omega) with h1 | h1 | h1 | h1 | h1 | h1 | h1 <;>
  rcases (show p.scale = 0 ∨ p.scale = 1 ∨ p.scale = 2 ∨ p.scale = 3 ∨ p.scale = 4 ∨
      p.scale = 5 ∨ p.scale = 6 by omega) with h2 | h2 | h2 | h2 | h2 | h2 | h2 <;>
  rw [h1, h2] <;> simp <;> omega

example : mmToDots ⟨false, 161925, 4⟩ = 230 := by decide

/-- 文書・fixture の値との一致。 -/
example : mmToDots ⟨false, 50, 0⟩ = 709 := by decide
example : mmToDots ⟨false, 10, 0⟩ = 142 := by decide
example : mmToDots ⟨false, 75, 0⟩ = 1063 := by decide
example : mmToDots ⟨false, 100, 0⟩ = 1417 := by decide
example : mmToDots ⟨false, 1, 0⟩ = 14 := by decide
example : widths ⟨false, 50, 0⟩ ⟨false, 1, 0⟩ = .ok (709, 723) := by rfl
example : widths ⟨false, 10, 0⟩ ⟨false, 1, 0⟩ = .ok (142, 156) := by rfl
example : Decimal.parse "-0.3175" = some ⟨true, 3175, 4⟩ := by rfl
example : Decimal.parse "1." = none := by rfl
example : Decimal.parse "" = none := by rfl

end Tepra.Dimensions
