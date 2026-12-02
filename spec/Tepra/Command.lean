/-
# コマンド符号化・ジョブ環境・ページ環境・ラスタの仕様

根拠:
- `docs/usb-protocol.md`「コマンド生成（静的解析）」「連続印刷のジョブ構造（2026-11-11）」
  「追加で判明した描画の不一致」
- `docs/lean-verification.md` §3（`command`・`header`/`page_header`・`rows` の性質）

実装（`src/`）は参照していない。
-/

namespace Tepra.Command

/-! ## 1コマンドの符号化（command）

`docs/usb-protocol.md`「コマンド生成（静的解析）」の例
`1b 7b 03 40 40 7d`、`1b 7b 07 7b 00 00 53 54 22 7d` から、形式は
`1b 7b [長さ] [種別] [データ…] [チェックサム] 7d`。
- 長さバイト＝データ長＋3（`docs/lean-verification.md` §3。例ではデータ0 byte で 03、4 byte で 07）
- チェックサム＝種別とデータの各 byte の和の下位8bit（`docs/usb-protocol.md`「共通 checksum」）
-/

/-- 長さバイトが 1 byte に収まるデータ長の上限（252+3=255）。
`docs/lean-verification.md` §5 の差分テストもデータ長 0〜252。 -/
def maxDataLength : Nat := 252

def checksum (op : UInt8) (data : List UInt8) : UInt8 :=
  ((op.toNat + (data.map UInt8.toNat).sum) % 256).toUInt8

/-- コマンドの符号化。データ長が `maxDataLength` を超える場合の長さバイトは下位8bitになるが、
その範囲は仕様の定義域外（オラクルは `parse_error` を返す）。 -/
def command (op : UInt8) (data : List UInt8) : List UInt8 :=
  [0x1b, 0x7b, (data.length + 3).toUInt8, op] ++ data ++ [checksum op data, 0x7d]

/-- 復号。形式・長さ・チェックサムをすべて検査する。 -/
def decode (bs : List UInt8) : Option (UInt8 × List UInt8) :=
  match bs with
  | a :: b :: len :: op :: rest =>
    if a = 0x1b ∧ b = 0x7b ∧ 3 ≤ len.toNat ∧ rest.length = len.toNat - 3 + 2 then
      let data := rest.take (len.toNat - 3)
      if rest.drop (len.toNat - 3) = [checksum op data, 0x7d] then some (op, data) else none
    else none
  | _ => none

theorem command_length (op : UInt8) (data : List UInt8) :
    (command op data).length = data.length + 6 := by
  simp [command]

theorem command_lengthByte (op : UInt8) (data : List UInt8) (h : data.length ≤ maxDataLength) :
    (command op data)[2]? = some (data.length + 3).toUInt8 ∧
      ((data.length + 3).toUInt8).toNat = data.length + 3 := by
  refine ⟨by simp [command], ?_⟩
  have : data.length + 3 < 256 := by simp [maxDataLength] at h; omega
  simpa using Nat.mod_eq_of_lt this

theorem command_checksumByte (op : UInt8) (data : List UInt8) :
    (command op data)[data.length + 4]? = some (checksum op data) ∧
      (checksum op data).toNat = (op.toNat + (data.map UInt8.toNat).sum) % 256 := by
  constructor
  · simp [command]
  · simp [checksum]

theorem command_frame (op : UInt8) (data : List UInt8) :
    (command op data).take 2 = [0x1b, 0x7b] ∧ (command op data)[3]? = some op ∧
      (command op data)[data.length + 5]? = some 0x7d ∧
      ((command op data).drop 4).take data.length = data := by
  simp [command]

/-- **往復性**: データ長が範囲内なら、符号化を復号すると元の (op, data) に戻る。 -/
theorem decode_command (op : UInt8) (data : List UInt8) (h : data.length ≤ maxDataLength) :
    decode (command op data) = some (op, data) := by
  have hlen : ((data.length + 3).toUInt8).toNat = data.length + 3 :=
    (command_lengthByte op data h).2
  simp only [command, List.cons_append, List.nil_append, decode, hlen]
  simp

/-- 範囲内では符号化は単射。 -/
theorem command_injective {op op' : UInt8} {data data' : List UInt8}
    (h : data.length ≤ maxDataLength) (h' : data'.length ≤ maxDataLength)
    (heq : command op data = command op' data') : op = op' ∧ data = data' := by
  have := decode_command op data h
  rw [heq, decode_command op' data' h'] at this
  simp only [Option.some.injEq, Prod.mk.injEq] at this
  exact ⟨this.1.symm, this.2.symm⟩

/-! ## リトルエンディアン整数 -/

def le16 (n : Nat) : List UInt8 := [(n % 256).toUInt8, (n / 256 % 256).toUInt8]

def le32 (n : Nat) : List UInt8 :=
  [(n % 256).toUInt8, (n / 256 % 256).toUInt8, (n / 65536 % 256).toUInt8,
   (n / 16777216 % 256).toUInt8]

def fromLe (bs : List UInt8) : Nat := bs.foldr (fun b acc => b.toNat + 256 * acc) 0

theorem fromLe_le16 (n : Nat) (h : n < 65536) : fromLe (le16 n) = n := by
  simp [fromLe, le16]; omega

theorem fromLe_le32 (n : Nat) (h : n < 4294967296) : fromLe (le32 n) = n := by
  simp [fromLe, le32]; omega

/-! ## ジョブ環境とページ環境（header / page_header）

`docs/usb-protocol.md`「コマンド生成（静的解析）」:

```text
1b 7b 03 40 40 7d
1b 7b 07 7b 00 00 53 54 22 7d
1b 7b 07 43 [4 data bytes] [checksum] 7d
1b 7b 04 44 [density] [checksum] 7d
1b 7b 03 47 47 7d
```
- C のデータは `01 01 01 01`（同「連続印刷のジョブ構造」「Cは既存の01 01 01 01を維持する」）。
- D は `ParameterKeyDensity=0` の `05`。
  仮定: CLI は濃度を変更しない（既定の濃度0）。README・設計書に濃度指定の記述がないため。
-/

def resetOp : UInt8 := 0x40
/-- リセット `1b 7b 03 40 40 7d`。ジョブ環境の先頭と、全ページ後の最終リセットに使う
（`docs/usb-protocol.md`「連続印刷のジョブ構造」）。 -/
def resetCmd : List UInt8 := command resetOp []

def cutData : List UInt8 := [0x01, 0x01, 0x01, 0x01]
def densityData : List UInt8 := [0x05]

def jobEnvironment : List UInt8 :=
  resetCmd ++ command 0x7b [0x00, 0x00, 0x53, 0x54] ++ command 0x43 cutData ++
    command 0x44 densityData ++ command 0x47 []

/-- `docs/usb-protocol.md` に記載のバイト列と一致する。 -/
theorem jobEnvironment_eq_doc :
    jobEnvironment =
      [0x1b, 0x7b, 0x03, 0x40, 0x40, 0x7d,
       0x1b, 0x7b, 0x07, 0x7b, 0x00, 0x00, 0x53, 0x54, 0x22, 0x7d,
       0x1b, 0x7b, 0x07, 0x43, 0x01, 0x01, 0x01, 0x01, 0x47, 0x7d,
       0x1b, 0x7b, 0x04, 0x44, 0x05, 0x49, 0x7d,
       0x1b, 0x7b, 0x03, 0x47, 0x47, 0x7d] := by decide

theorem resetCmd_eq_doc : resetCmd = [0x1b, 0x7b, 0x03, 0x40, 0x40, 0x7d] := by decide

/-- T に入る余白（dot）。`docs/usb-protocol.md`「追加で判明した描画の不一致」で
T は `min(画像幅, margin)`。`docs/lean-verification.md` §3「余白は幅で頭打ちにする」。

仮定: T のデータは u16 なので、さらに 65535 で頭打ちにする（文書は 16bit を超える余白を
扱っていない。下位16bitへの切り捨てで余白が小さくなるより、上限で止めるほうが自然）。 -/
def marginValue (w margin : Nat) : Nat := min (min w margin) 65535

/-- ページ環境: L と T の順（`docs/usb-protocol.md`「Command Level 5 の場合、`L` と `T` の順」）。
L は入力画像の横幅（送り方向のラスタ数）（同「Lは入力画像の横幅のまま」）。
仮定: `y`（`ParameterKeyPriorityPrintSetting=1` のときだけ追加）は送らない。CLI が
その設定を使うという記述がないため。
仮定: L は u32。幅が 2^32 以上の入力はオラクルが解析失敗として扱う。 -/
def pageHeader (w margin : Nat) : List UInt8 :=
  command 0x4c (le32 w) ++ command 0x54 (le16 (marginValue w margin))

/-- ジョブ環境＋最初のページ環境（`docs/usb-protocol.md`「最初だけ既存のジョブ環境＋L/Tを送信」）。 -/
def header (w margin : Nat) : List UInt8 := jobEnvironment ++ pageHeader w margin

theorem pageHeader_length (w margin : Nat) : (pageHeader w margin).length = 18 := by
  simp [pageHeader, command_length, le32, le16]

theorem jobEnvironment_length : jobEnvironment.length = 39 := by
  rw [jobEnvironment_eq_doc]; rfl

theorem header_length (w margin : Nat) : (header w margin).length = 57 := by
  simp [header, jobEnvironment_length, pageHeader_length]

theorem resetCmd_length : resetCmd.length = 6 := by rw [resetCmd_eq_doc]; rfl

/-- L は幅を、T は `min(幅, 余白)` を運ぶ。 -/
theorem pageHeader_fields (w margin : Nat) (hw : w < 4294967296) :
    decode ((pageHeader w margin).take 10) = some (0x4c, le32 w) ∧
    decode ((pageHeader w margin).drop 10) = some (0x54, le16 (marginValue w margin)) ∧
    fromLe (le32 w) = w ∧ fromLe (le16 (marginValue w margin)) = marginValue w margin ∧
    (min w margin ≤ 65535 → marginValue w margin = min w margin) ∧
    marginValue w margin ≤ w := by
  have h10 : (command 0x4c (le32 w)).length = 10 := by simp [command_length, le32]
  refine ⟨?_, ?_, fromLe_le32 w hw, ?_, ?_, ?_⟩
  · simp only [pageHeader]
    rw [List.take_append_of_le_length (by omega), ← h10, List.take_length]
    exact decode_command _ _ (by simp [le32, maxDataLength])
  · simp only [pageHeader]
    rw [List.drop_append_of_le_length (by omega), ← h10, List.drop_length, List.nil_append]
    exact decode_command _ _ (by simp [le16, maxDataLength])
  · exact fromLe_le16 _ (by unfold marginValue; omega)
  · intro h; unfold marginValue; omega
  · unfold marginValue; omega

/-- 余白は幅で頭打ち。 -/
theorem marginValue_le_width (w margin : Nat) : marginValue w margin ≤ w := by
  unfold marginValue; omega

/-- 50mm（709 dot）・余白14 dot の例。L=709（0x2c5）、T=14。 -/
example : pageHeader 709 14 =
    [0x1b, 0x7b, 0x07, 0x4c, 0xc5, 0x02, 0x00, 0x00, 0x13, 0x7d,
     0x1b, 0x7b, 0x05, 0x54, 0x0e, 0x00, 0x62, 0x7d] := by decide

/-! ## ラスタ（rows）

`docs/usb-protocol.md`「コマンド生成（静的解析）」:
- 各画像行の先頭に `1b 2e 00 00 00 01 [imageWidth u16 LE]`、続けて画素を8個ずつ MSB first。
- 画素値が180未満なら1（黒）。256画素なら8 byte のヘッダーと32 byte のデータで1行40 byte。
`docs/usb-protocol.md`「追加で判明した描画の不一致」:
- 元画像の横幅（x）が送り行、縦（y）がヘッド位置 `height-1-y` に対応する。

したがって元画像の列 x が1行（40 byte）になり、ヘッド位置 h（0〜255）のビットは
画素 (x, 255-h)。h のビットは `h/8` 番目の byte の MSB から `h%8` 番目。
-/

def headDots : Nat := 256
def bytesPerLine : Nat := 40

/-- 画素の黒判定（180未満）。ORACLE.md の入力は 00（黒）か ff（白）。 -/
def isBlack (v : UInt8) : Bool := decide (v.toNat < 180)

/-- 幅 `w` の元画像の画素 (x, y)。範囲外は白。 -/
def pixel (w : Nat) (pix : Array UInt8) (x y : Nat) : UInt8 := pix.getD (y * w + x) 0xff

def black (w : Nat) (pix : Array UInt8) (x y : Nat) : Bool := isBlack (pixel w pix x y)

def bv (b : Bool) (weight : Nat) : Nat := if b then weight else 0

/-- 8画素を MSB first で1 byte に詰める。 -/
def packByte (b0 b1 b2 b3 b4 b5 b6 b7 : Bool) : UInt8 :=
  (bv b0 128 + bv b1 64 + bv b2 32 + bv b3 16 + bv b4 8 + bv b5 4 + bv b6 2 + bv b7 1).toUInt8

/-- byte の MSB から `j` 番目のビット。 -/
def bitOf (v : UInt8) (j : Nat) : Bool := v.toNat.testBit (7 - j)

theorem bitOf_packByte : ∀ b0 b1 b2 b3 b4 b5 b6 b7 : Bool,
    bitOf (packByte b0 b1 b2 b3 b4 b5 b6 b7) 0 = b0 ∧ bitOf (packByte b0 b1 b2 b3 b4 b5 b6 b7) 1 = b1 ∧
    bitOf (packByte b0 b1 b2 b3 b4 b5 b6 b7) 2 = b2 ∧ bitOf (packByte b0 b1 b2 b3 b4 b5 b6 b7) 3 = b3 ∧
    bitOf (packByte b0 b1 b2 b3 b4 b5 b6 b7) 4 = b4 ∧ bitOf (packByte b0 b1 b2 b3 b4 b5 b6 b7) 5 = b5 ∧
    bitOf (packByte b0 b1 b2 b3 b4 b5 b6 b7) 6 = b6 ∧ bitOf (packByte b0 b1 b2 b3 b4 b5 b6 b7) 7 = b7 := by
  decide

/-- 列 x の `k` 番目のデータ byte（ヘッド位置 8k〜8k+7）。 -/
def lineByte (w : Nat) (pix : Array UInt8) (x k : Nat) : UInt8 :=
  let h := fun j => black w pix x (255 - (8 * k + j))
  packByte (h 0) (h 1) (h 2) (h 3) (h 4) (h 5) (h 6) (h 7)

/-- 行ヘッダー `1b 2e 00 00 00 01 [imageWidth u16 LE]`。imageWidth はヘッド方向の 256。 -/
def lineHeader : List UInt8 := [0x1b, 0x2e, 0x00, 0x00, 0x00, 0x01] ++ le16 headDots

theorem lineHeader_eq : lineHeader = [0x1b, 0x2e, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01] := by decide

/-- 元画像の列 x を送る1行（40 byte）。 -/
def line (w : Nat) (pix : Array UInt8) (x : Nat) : List UInt8 :=
  lineHeader ++ (List.range 32).map (lineByte w pix x)

/-- 元画像の列 `start`〜`stop-1` を送るラスタ。 -/
def rows (w start stop : Nat) (pix : Array UInt8) : List UInt8 :=
  (List.range' start (stop - start)).flatMap (line w pix)

theorem line_length (w : Nat) (pix : Array UInt8) (x : Nat) : (line w pix x).length = 40 := by
  simp [line, lineHeader_eq]

theorem flatMap_length_uniform {α β : Type} (f : α → List β) (n : Nat)
    (hf : ∀ a, (f a).length = n) : ∀ l : List α, (l.flatMap f).length = l.length * n
  | [] => by simp
  | a :: l => by
    simp only [List.flatMap_cons, List.length_append, hf, List.length_cons,
      flatMap_length_uniform f n hf l]
    rw [Nat.succ_mul]; omega

/-- **長さ**: rows の出力長は (END-START)×40。 -/
theorem rows_length (w start stop : Nat) (pix : Array UInt8) :
    (rows w start stop pix).length = (stop - start) * 40 := by
  unfold rows
  rw [flatMap_length_uniform _ 40 (line_length w pix)]
  simp

theorem getElem?_flatMap_uniform {α β : Type} (f : α → List β) (n : Nat)
    (hf : ∀ a, (f a).length = n) :
    ∀ (l : List α) (i m : Nat), m < n → (l.flatMap f)[n * i + m]? = (l[i]?).bind (fun a => (f a)[m]?)
  | [], i, m, _ => by simp
  | a :: l, 0, m, hm => by
    simp only [List.flatMap_cons, Nat.mul_zero, Nat.zero_add, List.getElem?_cons_zero,
      Option.bind_some]
    rw [List.getElem?_append_left (by rw [hf]; exact hm)]
  | a :: l, i + 1, m, hm => by
    simp only [List.flatMap_cons, List.getElem?_cons_succ]
    rw [List.getElem?_append_right (by rw [hf]; rw [Nat.mul_succ]; omega), hf]
    rw [show n * (i + 1) + m - n = n * i + m by rw [Nat.mul_succ]; omega]
    exact getElem?_flatMap_uniform f n hf l i m hm

/-- 出力から画素を復元する: 列 `i`（START からの相対）、縦位置 `y` の画素（黒なら 00、白なら ff）。 -/
def recoverPixel (out : List UInt8) (i y : Nat) : Option UInt8 :=
  (out[40 * i + 8 + (255 - y) / 8]?).map
    (fun v => if bitOf v ((255 - y) % 8) then 0x00 else 0xff)

theorem lineByte_bit (w : Nat) (pix : Array UInt8) (x y : Nat) (hy : y < 256) :
    bitOf (lineByte w pix x ((255 - y) / 8)) ((255 - y) % 8) = black w pix x y := by
  simp only [lineByte]
  have hj : (255 - y) % 8 < 8 := Nat.mod_lt _ (by decide)
  have key : 255 - (8 * ((255 - y) / 8) + (255 - y) % 8) = y := by omega
  generalize hk : (255 - y) / 8 = k at key
  generalize hjj : (255 - y) % 8 = j at key hj
  have hb := bitOf_packByte
    (black w pix x (255 - (8 * k + 0))) (black w pix x (255 - (8 * k + 1)))
    (black w pix x (255 - (8 * k + 2))) (black w pix x (255 - (8 * k + 3)))
    (black w pix x (255 - (8 * k + 4))) (black w pix x (255 - (8 * k + 5)))
    (black w pix x (255 - (8 * k + 6))) (black w pix x (255 - (8 * k + 7)))
  rcases (show j = 0 ∨ j = 1 ∨ j = 2 ∨ j = 3 ∨ j = 4 ∨ j = 5 ∨ j = 6 ∨ j = 7 by omega)
    with rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl <;>
    rw [← key] <;>
    first
    | exact hb.1 | exact hb.2.1 | exact hb.2.2.1 | exact hb.2.2.2.1 | exact hb.2.2.2.2.1
    | exact hb.2.2.2.2.2.1 | exact hb.2.2.2.2.2.2.1 | exact hb.2.2.2.2.2.2.2

/-- **復元**: rows の出力から、送った各列の各画素の黒白を復元できる（上下反転を含む）。 -/
theorem recoverPixel_rows (w start stop : Nat) (pix : Array UInt8) (x y : Nat)
    (hx1 : start ≤ x) (hx2 : x < stop) (hy : y < 256) :
    recoverPixel (rows w start stop pix) (x - start) y =
      some (if black w pix x y then 0x00 else 0xff) := by
  unfold recoverPixel rows
  have hk : (255 - y) / 8 < 32 := by omega
  rw [show 40 * (x - start) + 8 + (255 - y) / 8 = 40 * (x - start) + (8 + (255 - y) / 8) by omega]
  rw [getElem?_flatMap_uniform _ 40 (line_length w pix) _ _ _ (by omega)]
  rw [List.getElem?_range' (by omega)]
  simp only [Nat.one_mul, Option.bind_some]
  rw [show start + (x - start) = x by omega]
  unfold line
  rw [List.getElem?_append_right (by rw [lineHeader_eq]; simp)]
  rw [lineHeader_eq]
  simp only [List.length_cons, List.length_nil, Nat.reduceAdd, Nat.add_sub_cancel_left,
    List.getElem?_map, List.getElem?_range hk, Option.map_some]
  rw [lineByte_bit w pix x y hy]

/-- 元画像が二値（00 か ff）なら、復元した値は元の画素値に一致する。 -/
theorem recoverPixel_rows_binary (w start stop : Nat) (pix : Array UInt8) (x y : Nat)
    (hx1 : start ≤ x) (hx2 : x < stop) (hy : y < 256)
    (hbin : pixel w pix x y = 0x00 ∨ pixel w pix x y = 0xff) :
    recoverPixel (rows w start stop pix) (x - start) y = some (pixel w pix x y) := by
  rw [recoverPixel_rows w start stop pix x y hx1 hx2 hy]
  unfold black
  rcases hbin with h | h <;> rw [h] <;> decide

/-- **単射性**: 二値画像どうしで rows の出力が等しければ、送った列の画素はすべて等しい。 -/
theorem rows_injective (w start stop : Nat) (p q : Array UInt8)
    (hp : ∀ x y, pixel w p x y = 0x00 ∨ pixel w p x y = 0xff)
    (hq : ∀ x y, pixel w q x y = 0x00 ∨ pixel w q x y = 0xff)
    (heq : rows w start stop p = rows w start stop q) :
    ∀ x y, start ≤ x → x < stop → y < 256 → pixel w p x y = pixel w q x y := by
  intro x y h1 h2 hy
  have a := recoverPixel_rows_binary w start stop p x y h1 h2 hy (hp x y)
  have b := recoverPixel_rows_binary w start stop q x y h1 h2 hy (hq x y)
  rw [heq, b] at a
  exact (Option.some.inj a).symm

/-- 出力の各40 byte は行ヘッダーで始まる。 -/
theorem rows_lineHeader (w start stop : Nat) (pix : Array UInt8) (i m : Nat)
    (hi : i < stop - start) (hm : m < 8) :
    (rows w start stop pix)[40 * i + m]? = lineHeader[m]? := by
  unfold rows
  rw [getElem?_flatMap_uniform _ 40 (line_length w pix) _ _ _ (by omega),
    List.getElem?_range' hi]
  simp only [Option.bind_some, line]
  rw [List.getElem?_append_left (by rw [lineHeader_eq]; simpa using hm)]

end Tepra.Command
