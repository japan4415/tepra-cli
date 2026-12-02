/-
# オラクル（`lake exe oracle`）

`spec/ORACLE.md` の入出力規約に従い、標準入力の1行1要求に対して1行1応答を返す。
挙動はすべて `Tepra/*.lean` の仕様関数に委ね、ここでは字句の解析と整形だけを行う。
未知の要求、解析失敗、仕様の定義域外の入力には `parse_error` を返す。
-/
import Tepra

open Tepra

namespace Oracle

/-! ## 字句 -/

def hexDigit? (c : UInt8) : Option Nat :=
  if 48 ≤ c ∧ c ≤ 57 then some (c - 48).toNat
  else if 97 ≤ c ∧ c ≤ 102 then some (c - 87).toNat
  else none

/-- `HEX`: 小文字16進。空のバイト列は `-`。
仮定: 大文字・奇数桁・空文字列は解析失敗（ORACLE.md は「小文字16進表記」と定める）。 -/
def parseHex (s : String) : Option (Array UInt8) := Id.run do
  if s == "-" then return some #[]
  let bs := s.toUTF8
  if bs.size == 0 || bs.size % 2 != 0 then return none
  let mut out : Array UInt8 := Array.mkEmpty (bs.size / 2)
  for i in [0:bs.size / 2] do
    match hexDigit? bs[2 * i]!, hexDigit? bs[2 * i + 1]! with
    | some h, some l => out := out.push (h * 16 + l).toUInt8
    | _, _ => return none
  return some out

/-- `OP`: 1バイト。
仮定: ORACLE.md は OP を「1バイト」とだけ書き、10進か16進かを明記していない。バイト値は
この規約で16進（HEX）表記なので、ちょうど2桁の小文字16進とした。 -/
def parseByte (s : String) : Option UInt8 :=
  match parseHex s with
  | some a => if a.size == 1 then some a[0]! else none
  | none => none

/-- 10進の自然数（`[0-9]+`）。 -/
def parseNat (s : String) : Option Nat := Dimensions.parseDigits s.toList

/-- 10進の整数（`-?[0-9]+`）。 -/
def parseInt (s : String) : Option Int :=
  match s.toList with
  | '-' :: rest => (Dimensions.parseDigits rest).map (fun n => -(n : Int))
  | cs => (Dimensions.parseDigits cs).map (fun n => (n : Int))

/-- `LIST` of `HEX`。空のリストは `-`。
仮定: `-` 単独は「空のリスト」と読む（要素1個の空バイト列とは読まない）。 -/
def parseHexList (s : String) : Option (List (List UInt8)) :=
  if s == "-" then some []
  else (s.splitOn ",").mapM (fun t => (parseHex t).map Array.toList)

def hexChars : Array Char := "0123456789abcdef".toList.toArray

def pushHex (acc : String) (b : UInt8) : String :=
  (acc.push hexChars[b.toNat / 16]!).push hexChars[b.toNat % 16]!

def hexOf (l : List UInt8) : String :=
  if l.isEmpty then "-" else l.foldl pushHex ""

def listOf (l : List String) : String :=
  if l.isEmpty then "-" else ",".intercalate l

def natList (l : List Nat) : String := listOf (l.map toString)

def bit (b : Bool) : String := if b then "1" else "0"

/-! ## 応答の整形 -/

def activityName : Status.Activity → String
  | .idle => "idle" | .busy => "busy" | .waiting => "waiting" | .unknown => "unknown"

def errorName : Status.DeviceError → String
  | .none_reported => "none_reported"
  | .no_tape_cartridge => "no_tape_cartridge"
  | .cover_open => "cover_open"
  | .power_off_cancel => "power_off_cancel"
  | .unknown_device_error => "unknown_device_error"

def profileName : Status.Profile → String
  | .observed_24mm => "observed_24mm" | .unknown => "unknown"

def okOrErr (r : Except Nat Unit) : String :=
  match r with
  | .ok () => "ok"
  | .error e => s!"err {e}"

/-- 2^32（L の u32）。 -/
def u32Limit : Nat := 4294967296

/-! ## 要求の処理 -/

def handleRuntimeStatus (hex : String) : Option String := do
  let b ← parseHex hex
  pure <| match Status.runtimeStatus b.toList with
    | .ok st => s!"ok {st}"
    | .error e => s!"err {e}"

def handlePreflight (tape hex : String) : Option String := do
  let t ← parseNat tape
  let b ← parseHex hex
  pure (okOrErr (Status.preflight t b.toList))

def handleCompletion (list : String) : Option String := do
  let rs ← parseHexList list
  pure <| match Status.completion rs with
    | .done i t => s!"done {i} {natList t.trans} {bit t.trunc}"
    | .err i e => s!"err {i} {e}"
    | .pending t => s!"pending {natList t.trans} {bit t.trunc}"

def handleStatus (hex : String) : Option String := do
  let b ← parseHex hex
  pure <| match Status.status b.toList with
    | .error e => s!"err {e}"
    | .ok s =>
      let tape := match s.tapeMm with
        | some mm => toString mm
        | none => "null"
      let fields := listOf (s.fields.map fun (k, v) => s!"{k}={v}")
      s!"ok {activityName s.activity} {errorName s.error} {s.errCode} {profileName s.profile} " ++
        s!"{bit s.preflightMatches} {tape} {fields}"

def handleCommand (op hex : String) : Option String := do
  let o ← parseByte op
  let d ← parseHex hex
  -- 定義域外（長さバイトに収まらない）データは解析失敗として扱う。
  if d.size > Command.maxDataLength then none
  pure (hexOf (Command.command o d.toList))

def handleHeader (w m : String) (pageOnly : Bool) : Option String := do
  let w ← parseNat w
  let m ← parseNat m
  if w ≥ u32Limit then none
  pure (hexOf (if pageOnly then Command.pageHeader w m else Command.header w m))

/-- 幅 `w`×256 の画素列を検査する。 -/
def parsePixels (w : Nat) (hex : String) : Option (Array UInt8) := do
  let p ← parseHex hex
  if p.size != w * Command.headDots then none
  pure p

def handleRows (w start stop pix : String) : Option String := do
  let w ← parseNat w
  let s ← parseNat start
  let e ← parseNat stop
  let p ← parsePixels w pix
  -- 仮定: START ≤ END ≤ W 以外は定義域外。
  if s > e || e > w then none
  pure (hexOf (Command.rows w s e p))

def outcomeStr : Job.Outcome → String
  | .completed t => s!"completed:{natList t.trans}:{bit t.trunc}"
  | .err e => s!"err:{e}"
  | .pending => "pending"

def handleJob (w m copies pix statuses : String) : Option String := do
  let w ← parseNat w
  let m ← parseNat m
  let c ← parseInt copies
  if w ≥ u32Limit then none
  let p ← parsePixels w pix
  let sts ← parseHexList statuses
  let r := Job.job w m c p sts
  pure s!"{outcomeStr r.outcome} {r.submitted} {listOf (r.sends.map hexOf)}"

def handleCopies (n : String) : Option String := do
  let n ← parseInt n
  pure (okOrErr (Dimensions.copies n))

def handleDimensions (w h : String) : Option String := do
  let w ← parseInt w
  let h ← parseInt h
  pure (okOrErr (Dimensions.dimensions w h))

def handleWidths (c p : String) : Option String := do
  let c ← Dimensions.Decimal.parse c
  let p ← Dimensions.Decimal.parse p
  pure <| match Dimensions.widths c p with
    | .ok (cw, ow) => s!"ok {cw} {ow}"
    | .error e => s!"err {e}"

def handle (line : String) : String :=
  let r : Option String :=
    match line.splitOn " " with
    | ["runtime_status", h] => handleRuntimeStatus h
    | ["preflight", t, h] => handlePreflight t h
    | ["completion", l] => handleCompletion l
    | ["status", h] => handleStatus h
    | ["command", o, h] => handleCommand o h
    | ["header", w, m] => handleHeader w m false
    | ["page_header", w, m] => handleHeader w m true
    | ["rows", w, s, e, p] => handleRows w s e p
    | ["job", w, m, c, p, s] => handleJob w m c p s
    | ["copies", n] => handleCopies n
    | ["dimensions", w, h] => handleDimensions w h
    | ["widths", c, p] => handleWidths c p
    | _ => none
  r.getD "parse_error"

/-- 行末の `\n`（と直前の `\r`）を取り除く。 -/
def chomp (s : String) : String :=
  let s := if s.endsWith "\n" then s.dropEnd 1 |>.toString else s
  if s.endsWith "\r" then s.dropEnd 1 |>.toString else s

/-- 1行ずつ読み、1行ずつ応答する。応答は1行分を1回の書き込みにまとめる。
既定では毎行 flush する（呼び出し側が1行書くごとに応答を待っても止まらない）。10万行で
0.2秒程度。`TEPRA_ORACLE_BATCH=1` なら最大1024行・1MiB ごとと入力の終わりにだけ flush する。 -/
partial def loop (stdin stdout : IO.FS.Stream) (flushEach : Bool) (buf : String) (n : Nat) :
    IO Unit := do
  let line ← stdin.getLine
  if line.isEmpty then
    stdout.putStr buf
    stdout.flush
    return
  let buf := (buf ++ handle (chomp line)).push '\n'
  if flushEach || n + 1 ≥ 1024 || buf.utf8ByteSize ≥ 1048576 then
    stdout.putStr buf
    stdout.flush
    loop stdin stdout flushEach "" 0
  else
    loop stdin stdout flushEach buf (n + 1)

end Oracle

def main : IO Unit := do
  let stdin ← IO.getStdin
  let stdout ← IO.getStdout
  let flushEach := (← IO.getEnv "TEPRA_ORACLE_BATCH") != some "1"
  Oracle.loop stdin stdout flushEach "" 0
