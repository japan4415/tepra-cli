/-
# 印刷ジョブ全体（job）の仕様

根拠:
- `docs/usb-protocol.md`「連続印刷のジョブ構造（2026-11-11）」: ジョブ環境を1回送り、各ページで
  L/T → ラスタ → `0c` を繰り返し、全ページ後に `1b 7b 03 40 40 7d` を1回送ってから完了を待つ。
  2枚目以降はジョブ環境へ戻らない。`copies_submitted` は各ラスタと `0c` の送信完了数。
- `docs/usb-protocol.md`「コマンド生成（静的解析）」: 最大1024行をまとめて送信し、chunk ごとに
  状態確認する。
- `docs/usb-validation.md`「ソフトウェアの検証」: ヘッダー、1024行ごとのラスタ、form feed、
  reset の順。機器エラーで後続送信と再送が止まる。完了待ちに入る前の busy は完了根拠にしない。
- `README.md`「このMacからUSB印刷する」（`--copies`、`copies_submitted`）
- `spec/ORACLE.md`「`job`」（STATUSES を使い切った後の状態取得は期限切れ → `pending`）
- `tests/fixtures/usb/hardware-2026-11-11.json`: raster 中に ER=35 を受けた試行の
  `observed_st_transitions` が `[0, 2]`。送信中の状態確認の ST も遷移記録に入る根拠。

実装（`src/`）は参照していない。

仮定（文書が決めていない点）:
- 送信前検査（preflight）はこのジョブに含めない。STATUSES の先頭は最初のラスタ chunk 後の
  状態確認の応答とする。送信前検査は control request で bulk 転送ではなく、`preflight` 要求で
  別に検証する。
- bulk 転送の単位: ジョブ環境＋最初の L/T で1回、2枚目以降の L/T で1回、ラスタ1 chunk
  （最大1024列）で1回、`0c` で1回、最終リセットで1回。ORACLE.md の `header` が
  ジョブ環境＋最初のページ環境を1つの HEX として返すことに合わせた。
- 状態確認はラスタ chunk の送信後だけに行う（`docs/usb-protocol.md`「chunk ごとに状態確認」）。
  ヘッダー・`0c`・最終リセットの後には行わない。
- 完了時の遷移記録（TRANS）は完了待ちで観測した ST だけ（`docs/usb-protocol.md`
  「実装後の確認結果」の「完了待ちで観測したST遷移は`[2, 0]`」）。

  判断（差分テストの振り分け、`docs/lean-findings.md`）: 初版は送信中の状態確認から通しで
  記録していたが、文書の記述に合わせた。なお失敗時の `error.context` の遷移記録は送信前検査を
  含む試行全体のもので（fixture の `[0, 2]`）、同じ名前で範囲が異なる。
- 枚数・寸法の検査は送信前に行い、違反なら何も送らず終了コード2。
-/

import Tepra.Status
import Tepra.Command
import Tepra.Dimensions

namespace Tepra.Job

open Tepra.Status Tepra.Command

/-- 1回の bulk 転送で送るラスタの最大行数（`docs/usb-protocol.md`「最大1024行をまとめて送信」）。 -/
def chunkLines : Nat := 1024

/-- 元画像の列 0〜w-1 を 1024 列ずつに分けた [start, stop) の列。 -/
def chunks (w : Nat) : List (Nat × Nat) :=
  (List.range ((w + chunkLines - 1) / chunkLines)).map
    (fun i => (i * chunkLines, min ((i + 1) * chunkLines) w))

/-- 改ページ（`docs/usb-protocol.md`「ラスタの送信後に…`0c`を1byte送る」）。 -/
def formFeed : List UInt8 := [0x0c]

/-- ジョブの計画（応答に依存しない動作の列）。 -/
inductive Action where
  | send (bs : List UInt8)
  /-- 状態応答を1つ読み、送信後の状態検査をする -/
  | check
  /-- 1枚分（ラスタと `0c`）の送信を終えた -/
  | submitted

/-- `c` 枚目（0始まり）の動作。2枚目以降は L/T から始める。 -/
def copyPlan (w margin : Nat) (pix : Array UInt8) (c : Nat) : List Action :=
  (if c = 0 then [] else [.send (pageHeader w margin)]) ++
    ((chunks w).flatMap fun ch => [.send (rows w ch.1 ch.2 pix), .check]) ++
    [.send formFeed, .submitted]

def plan (w margin n : Nat) (pix : Array UInt8) : List Action :=
  .send (header w margin) :: ((List.range n).flatMap (copyPlan w margin pix) ++ [.send resetCmd])

/-- 外から見える出来事: bulk 転送か、状態応答の受信。 -/
inductive Event where
  | send (bs : List UInt8)
  | recv (b : List UInt8)

inductive Outcome where
  | completed (t : Trace)
  | err (exit : Nat)
  /-- 応答待ちのまま期限切れ -/
  | pending

structure ExecState where
  /-- まだ読んでいない状態応答 -/
  statuses : List (List UInt8)
  trace : Trace
  events : List Event
  submitted : Nat

inductive ExecResult where
  | finished (s : ExecState)
  | stopped (o : Outcome) (s : ExecState)

/-- 計画の実行。状態応答が尽きたら期限切れ、検査に失敗したら直ちに止める（以後送信しない）。 -/
def exec : List Action → ExecState → ExecResult
  | [], s => .finished s
  | .send bs :: rest, s => exec rest { s with events := s.events ++ [.send bs] }
  | .submitted :: rest, s => exec rest { s with submitted := s.submitted + 1 }
  | .check :: rest, s =>
    match s.statuses with
    | [] => .stopped .pending s
    | b :: bs =>
      match runtimeStatus b with
      | .error e => .stopped (.err e) { s with statuses := bs, events := s.events ++ [.recv b] }
      | .ok st =>
        exec rest { s with statuses := bs, events := s.events ++ [.recv b], trace := s.trace.push st }

structure JobResult where
  outcome : Outcome
  /-- ラスタと改ページの送信を終えた枚数 -/
  submitted : Nat
  events : List Event

def sendsOf (evs : List Event) : List (List UInt8) :=
  evs.filterMap fun | .send b => some b | .recv _ => none

def JobResult.sends (r : JobResult) : List (List UInt8) := sendsOf r.events

theorem sendsOf_append (a b : List Event) : sendsOf (a ++ b) = sendsOf a ++ sendsOf b := by
  simp [sendsOf, List.filterMap_append]

theorem sendsOf_map_recv (l : List (List UInt8)) : sendsOf (l.map Event.recv) = [] := by
  induction l with
  | nil => rfl
  | cons a l ih => exact ih

/-- 計画を実行し、最終リセット後に完了を待つ。完了待ちの busy 観測と遷移記録は空から始める。 -/
def runPlan (w margin n : Nat) (pix : Array UInt8) (statuses : List (List UInt8)) : JobResult :=
  match exec (plan w margin n pix) ⟨statuses, Trace.empty, [], 0⟩ with
  | .stopped o s => ⟨o, s.submitted, s.events⟩
  | .finished s =>
    match completionFrom false Trace.empty 0 s.statuses with
    | .done i t => ⟨.completed t, s.submitted, s.events ++ (s.statuses.take (i + 1)).map .recv⟩
    | .err i e => ⟨.err e, s.submitted, s.events ++ (s.statuses.take (i + 1)).map .recv⟩
    | .pending _ => ⟨.pending, s.submitted, s.events ++ s.statuses.map .recv⟩

/-- 印刷ジョブ全体。`pix` は幅 `w`×高さ256 の元画像。 -/
def job (w margin : Nat) (copies : Int) (pix : Array UInt8) (statuses : List (List UInt8)) :
    JobResult :=
  match Dimensions.copies copies with
  | .error e => ⟨.err e, 0, []⟩
  | .ok () =>
    match Dimensions.dimensions (w : Int) 256 with
    | .error e => ⟨.err e, 0, []⟩
    | .ok () => runPlan w margin copies.toNat pix statuses

/-! ## 計画の静的な性質 -/

def sendActs (acts : List Action) : List (List UInt8) :=
  acts.filterMap fun | .send b => some b | _ => none

def isSubmitted : Action → Bool
  | .submitted => true
  | _ => false

theorem sendActs_append (a b : List Action) : sendActs (a ++ b) = sendActs a ++ sendActs b := by
  simp [sendActs, List.filterMap_append]

theorem sendActs_flatMap {α : Type} (f : α → List Action) :
    ∀ l : List α, sendActs (l.flatMap f) = l.flatMap (fun a => sendActs (f a))
  | [] => rfl
  | a :: l => by
    simp only [List.flatMap_cons, sendActs_append, sendActs_flatMap f l]

theorem sendActs_chunks (w : Nat) (pix : Array UInt8) :
    ∀ l : List (Nat × Nat),
      sendActs (l.flatMap fun ch => [.send (rows w ch.1 ch.2 pix), .check]) =
        l.map (fun ch => rows w ch.1 ch.2 pix)
  | [] => rfl
  | a :: l => by
    simp only [List.flatMap_cons, sendActs_append, sendActs_chunks w pix l, List.map_cons]
    rfl

theorem sendActs_copyPlan (w margin : Nat) (pix : Array UInt8) (c : Nat) :
    sendActs (copyPlan w margin pix c) =
      (if c = 0 then [] else [pageHeader w margin]) ++
        (chunks w).map (fun ch => rows w ch.1 ch.2 pix) ++ [formFeed] := by
  unfold copyPlan
  simp only [sendActs_append, sendActs_chunks]
  congr 2
  · split <;> rfl

/-- 計画どおりに送られる bulk 転送の列。 -/
def planSends (w margin n : Nat) (pix : Array UInt8) : List (List UInt8) :=
  header w margin ::
    ((List.range n).flatMap (fun c =>
      (if c = 0 then [] else [pageHeader w margin]) ++
        (chunks w).map (fun ch => rows w ch.1 ch.2 pix) ++ [formFeed]) ++ [resetCmd])

theorem sendActs_cons_send (b : List UInt8) (l : List Action) :
    sendActs (.send b :: l) = b :: sendActs l := rfl

theorem sendActs_plan (w margin n : Nat) (pix : Array UInt8) :
    sendActs (plan w margin n pix) = planSends w margin n pix := by
  unfold plan planSends
  rw [sendActs_cons_send, sendActs_append, sendActs_flatMap]
  simp only [sendActs_copyPlan]
  rfl

theorem filter_flatMap_range {α : Type} (f : Nat → List α) (p : α → Bool) (k : Nat)
    (h : ∀ c, ((f c).filter p).length = k) :
    ∀ n, (((List.range n).flatMap f).filter p).length = n * k
  | 0 => by simp
  | n + 1 => by
    rw [List.range_succ, List.flatMap_append, List.filter_append, List.length_append,
      filter_flatMap_range f p k h n]
    simp [h, Nat.succ_mul]

theorem beq_false_of_length {a b : List UInt8} (h : a.length ≠ b.length) : (a == b) = false := by
  cases hab : (a == b)
  · rfl
  · exact absurd (congrArg List.length (beq_iff_eq.mp hab)) h

theorem rows_length_ne (w s e : Nat) (pix : Array UInt8) (k : Nat) (hk : k % 40 ≠ 0) :
    (rows w s e pix).length ≠ k := by
  rw [rows_length]; intro h; subst h; simp at hk

/-- 1枚分の送信の中で、長さ `k`（40の倍数でなく 18 でもない）の送信を数える補題。 -/
theorem copySends_filter (w margin : Nat) (pix : Array UInt8) (c : Nat) (x : List UInt8)
    (hx40 : x.length % 40 ≠ 0) (hx18 : x.length ≠ 18) :
    (((if c = 0 then [] else [pageHeader w margin]) ++
        (chunks w).map (fun ch => rows w ch.1 ch.2 pix) ++ [formFeed]).filter (· == x)) =
      [formFeed].filter (· == x) := by
  have hph : (pageHeader w margin == x) = false :=
    beq_false_of_length (by rw [pageHeader_length]; exact fun h => hx18 h.symm)
  have hrows : ((chunks w).map (fun ch => rows w ch.1 ch.2 pix)).filter (· == x) = [] := by
    rw [List.filter_eq_nil_iff]
    intro r hr
    obtain ⟨ch, -, rfl⟩ := List.mem_map.mp hr
    simp only [beq_false_of_length (rows_length_ne w ch.1 ch.2 pix x.length hx40),
      Bool.false_eq_true, not_false_eq_true]
  rw [List.filter_append, List.filter_append, hrows]
  split <;> simp [hph]

/-- 改ページ（`0c` 単独送信）の数は枚数に等しい。 -/
theorem planSends_formFeed_count (w margin n : Nat) (pix : Array UInt8) :
    ((planSends w margin n pix).filter (· == formFeed)).length = n := by
  unfold planSends
  rw [List.filter_cons, List.filter_append,
    beq_false_of_length (by rw [header_length]; decide)]
  simp only [Bool.false_eq_true, ite_false, List.length_append]
  rw [filter_flatMap_range _ _ 1 (fun c => by
    rw [copySends_filter w margin pix c formFeed (by decide) (by decide)]; decide)]
  rw [show [resetCmd].filter (· == formFeed) = [] by
    simp [beq_false_of_length (by rw [resetCmd_length]; decide : resetCmd.length ≠ formFeed.length)]]
  simp

/-- ジョブ環境（header）の送信はちょうど1回。 -/
theorem planSends_header_count (w margin n : Nat) (pix : Array UInt8) :
    ((planSends w margin n pix).filter (· == header w margin)).length = 1 := by
  unfold planSends
  have hl := header_length w margin
  rw [List.filter_cons]
  simp only [beq_self_eq_true, ite_true, List.length_cons, List.filter_append, List.length_append]
  rw [filter_flatMap_range _ _ 0 (fun c => by
    rw [copySends_filter w margin pix c _ (by rw [hl]; decide) (by rw [hl]; decide)]
    simp [beq_false_of_length (by rw [hl]; decide : formFeed.length ≠ (header w margin).length)])]
  simp [beq_false_of_length (by rw [hl, resetCmd_length]; decide :
    resetCmd.length ≠ (header w margin).length)]

/-- 最終リセットの送信はちょうど1回で、最後の送信である。 -/
theorem planSends_reset (w margin n : Nat) (pix : Array UInt8) :
    ((planSends w margin n pix).filter (· == resetCmd)).length = 1 ∧
      (planSends w margin n pix).getLast? = some resetCmd := by
  have hl := resetCmd_length
  constructor
  · unfold planSends
    rw [List.filter_cons, beq_false_of_length (by rw [header_length, hl]; decide)]
    simp only [Bool.false_eq_true, ite_false, List.filter_append, List.length_append]
    rw [filter_flatMap_range _ _ 0 (fun c => by
      rw [copySends_filter w margin pix c _ (by rw [hl]; decide) (by rw [hl]; decide)]
      simp [beq_false_of_length (by rw [hl]; decide : formFeed.length ≠ resetCmd.length)])]
    simp
  · unfold planSends
    rw [← List.cons_append, List.getLast?_append]
    simp

/-! ## 実行の性質 -/

def countSubmitted (acts : List Action) : Nat := (acts.filter isSubmitted).length

theorem countSubmitted_nil : countSubmitted [] = 0 := rfl
theorem countSubmitted_send (b : List UInt8) (l : List Action) :
    countSubmitted (.send b :: l) = countSubmitted l := by
  unfold countSubmitted; rw [List.filter_cons]; rfl
theorem countSubmitted_check (l : List Action) :
    countSubmitted (.check :: l) = countSubmitted l := by
  unfold countSubmitted; rw [List.filter_cons]; rfl
theorem countSubmitted_submitted (l : List Action) :
    countSubmitted (.submitted :: l) = countSubmitted l + 1 := by
  unfold countSubmitted; rw [List.filter_cons]; rfl

theorem countSubmitted_plan (w margin n : Nat) (pix : Array UInt8) :
    countSubmitted (plan w margin n pix) = n := by
  unfold countSubmitted plan
  simp only [List.filter_cons, isSubmitted, Bool.false_eq_true, ite_false, List.filter_append,
    List.length_append]
  rw [filter_flatMap_range _ _ 1 (fun c => by
    unfold copyPlan
    have : ((chunks w).flatMap fun ch =>
        [Action.send (rows w ch.1 ch.2 pix), Action.check]).filter isSubmitted = [] := by
      rw [List.filter_eq_nil_iff]
      intro a ha
      obtain ⟨ch, -, ha⟩ := List.mem_flatMap.mp ha
      simp only [List.mem_cons, List.mem_nil_iff, or_false] at ha
      rcases ha with rfl | rfl <;> simp [isSubmitted]
    rw [List.filter_append, List.filter_append, this]
    split <;> rfl)]
  simp

/-- 計画を最後まで実行したら、計画中の送信がすべてこの順に出て、`submitted` の数だけ数える。 -/
theorem exec_finished :
    ∀ (acts : List Action) (s s' : ExecState), exec acts s = .finished s' →
      sendsOf s'.events = sendsOf s.events ++ sendActs acts ∧
        s'.submitted = s.submitted + countSubmitted acts ∧
        ∃ k, s'.statuses = s.statuses.drop k := by
  intro acts
  induction acts with
  | nil =>
    intro s s' h
    simp only [exec, ExecResult.finished.injEq] at h
    subst h
    exact ⟨by simp [sendActs], by simp [countSubmitted_nil], 0, by simp⟩
  | cons a rest ih =>
    intro s s' h
    cases a with
    | send bs =>
      simp only [exec] at h
      obtain ⟨h1, h2, k, h3⟩ := ih _ _ h
      refine ⟨?_, ?_, k, h3⟩
      · rw [h1, sendActs_cons_send]; simp [sendsOf, List.filterMap_append]
      · rw [h2, countSubmitted_send]
    | submitted =>
      simp only [exec] at h
      obtain ⟨h1, h2, k, h3⟩ := ih _ _ h
      refine ⟨?_, ?_, k, h3⟩
      · rw [h1]; rfl
      · rw [h2, countSubmitted_submitted]; dsimp only; omega
    | check =>
      simp only [exec] at h
      split at h
      · cases h
      · rename_i b bs hst
        split at h
        · cases h
        · obtain ⟨h1, h2, k, h3⟩ := ih _ _ h
          refine ⟨?_, ?_, k + 1, ?_⟩
          · rw [h1]; simp [sendsOf, List.filterMap_append]; rfl
          · rw [h2, countSubmitted_check]
          · rw [h3, hst]; simp

/-- 実行が `completed` で止まることはない（完了は完了待ちでだけ確定する）。 -/
theorem exec_stopped_ne_completed :
    ∀ (acts : List Action) (s s' : ExecState) (t : Trace),
      exec acts s ≠ .stopped (.completed t) s' := by
  intro acts
  induction acts with
  | nil => intro s s' t h; simp [exec] at h
  | cons a rest ih =>
    intro s s' t h
    cases a with
    | send bs => simp only [exec] at h; exact ih _ _ _ h
    | submitted => simp only [exec] at h; exact ih _ _ _ h
    | check =>
      simp only [exec] at h
      split at h
      · simp at h
      · split at h
        · simp at h
        · exact ih _ _ _ h

/-- 出来事が「受理された応答の受信」か送信である。 -/
def GoodEv : Event → Prop
  | .send _ => True
  | .recv b => Good b

def AllGood (evs : List Event) : Prop := ∀ e ∈ evs, GoodEv e

/-- 最後の出来事を除いてすべて GoodEv。 -/
def AllGoodButLast (evs : List Event) : Prop :=
  ∀ j e, evs[j]? = some e → j + 1 < evs.length → GoodEv e

theorem AllGood.butLast {evs : List Event} (h : AllGood evs) : AllGoodButLast evs :=
  fun _ e he _ => h e (List.mem_of_getElem? he)

theorem AllGood.append {a b : List Event} (ha : AllGood a) (hb : AllGood b) : AllGood (a ++ b) := by
  intro e he
  rcases List.mem_append.mp he with h | h
  · exact ha e h
  · exact hb e h

theorem allGoodButLast_snoc {a : List Event} (ha : AllGood a) (e : Event) :
    AllGoodButLast (a ++ [e]) := by
  intro j e' he hj
  simp only [List.length_append, List.length_cons, List.length_nil] at hj
  rw [List.getElem?_append_left (by omega)] at he
  exact ha e' (List.mem_of_getElem? he)

theorem exec_good :
    ∀ (acts : List Action) (s : ExecState), AllGood s.events →
      (∀ s', exec acts s = .finished s' → AllGood s'.events) ∧
      (∀ o s', exec acts s = .stopped o s' → AllGoodButLast s'.events) := by
  intro acts
  induction acts with
  | nil =>
    intro s hs
    refine ⟨fun s' h => ?_, fun o s' h => ?_⟩
    · simp only [exec, ExecResult.finished.injEq] at h; subst h; exact hs
    · simp [exec] at h
  | cons a rest ih =>
    intro s hs
    cases a with
    | send bs =>
      have hs' : AllGood (s.events ++ [Event.send bs]) :=
        hs.append (by intro e he; simp at he; subst he; trivial)
      simp only [exec]
      exact ih _ hs'
    | submitted =>
      simp only [exec]
      exact ih _ hs
    | check =>
      refine ⟨fun s' h => ?_, fun o s' h => ?_⟩
      · simp only [exec] at h
        split at h
        · cases h
        · rename_i b bs _
          split at h
          · cases h
          · rename_i st hst
            have hs' : AllGood (s.events ++ [Event.recv b]) :=
              hs.append (by intro e he; simp at he; subst he; exact ⟨st, hst⟩)
            exact (ih _ hs').1 s' h
      · simp only [exec] at h
        split at h
        · simp only [ExecResult.stopped.injEq] at h
          obtain ⟨-, rfl⟩ := h
          exact hs.butLast
        · rename_i b bs _
          split at h
          · simp only [ExecResult.stopped.injEq] at h
            obtain ⟨-, rfl⟩ := h
            exact allGoodButLast_snoc hs _
          · rename_i st hst
            have hs' : AllGood (s.events ++ [Event.recv b]) :=
              hs.append (by intro e he; simp at he; subst he; exact ⟨st, hst⟩)
            exact (ih _ hs').2 o s' h

theorem exec_trace_inv :
    ∀ (acts : List Action) (s s' : ExecState), s.trace.Inv → exec acts s = .finished s' →
      s'.trace.Inv := by
  intro acts
  induction acts with
  | nil => intro s s' hs h; simp only [exec, ExecResult.finished.injEq] at h; subst h; exact hs
  | cons a rest ih =>
    intro s s' hs h
    cases a with
    | send bs => simp only [exec] at h; refine ih _ _ ?_ h; exact hs
    | submitted => simp only [exec] at h; refine ih _ _ ?_ h; exact hs
    | check =>
      simp only [exec] at h
      split at h
      · cases h
      · split at h
        · cases h
        · rename_i st _
          exact ih _ _ (Trace.push_inv st hs) h

/-! ## ジョブの性質 -/

/-- 完了したジョブは、枚数・寸法の検査を通り、計画を最後まで実行して完了待ちで done になった。 -/
theorem job_completed_inv {w margin : Nat} {copies : Int} {pix : Array UInt8}
    {statuses : List (List UInt8)} {t : Trace}
    (h : (job w margin copies pix statuses).outcome = .completed t) :
    (1 ≤ copies ∧ copies ≤ 20) ∧ (1 ≤ w ∧ w ≤ 1417) ∧
      ∃ s i, exec (plan w margin copies.toNat pix) ⟨statuses, Trace.empty, [], 0⟩ = .finished s ∧
        completionFrom false Trace.empty 0 s.statuses = .done i t ∧
        job w margin copies pix statuses =
          ⟨.completed t, s.submitted, s.events ++ (s.statuses.take (i + 1)).map .recv⟩ := by
  unfold job at h ⊢
  cases hc : Dimensions.copies copies with
  | error e => rw [hc] at h; cases h
  | ok u =>
    cases hd : Dimensions.dimensions (w : Int) 256 with
    | error e => rw [hc, hd] at h; cases h
    | ok u' =>
      have hc' := (Dimensions.copies_ok_iff copies).mp hc
      have hd' := (Dimensions.dimensions_ok_iff w 256).mp hd
      refine ⟨hc', ⟨by omega, by omega⟩, ?_⟩
      rw [hc, hd] at h
      simp only at h ⊢
      unfold runPlan at h ⊢
      split at h
      · next o s0 hs0 =>
        simp only at h
        subst h
        exact absurd hs0 (exec_stopped_ne_completed _ _ _ _)
      · rename_i s hs
        split at h
        · rename_i i t' hdone
          simp only [Outcome.completed.injEq] at h
          subst h
          exact ⟨s, i, hs, hdone, by simp⟩
        · simp at h
        · simp at h

/-- **完了したら SUBMITTED＝COPIES**。 -/
theorem job_completed_submitted {w margin : Nat} {copies : Int} {pix : Array UInt8}
    {statuses : List (List UInt8)} {t : Trace}
    (h : (job w margin copies pix statuses).outcome = .completed t) :
    (job w margin copies pix statuses).submitted = copies.toNat := by
  obtain ⟨-, -, s, i, hs, -, hj⟩ := job_completed_inv h
  rw [hj]
  have := (exec_finished _ _ _ hs).2.1
  simp only [Nat.zero_add] at this
  rw [this, countSubmitted_plan]

/-- 完了したジョブの送信列は計画どおり。 -/
theorem job_completed_sends {w margin : Nat} {copies : Int} {pix : Array UInt8}
    {statuses : List (List UInt8)} {t : Trace}
    (h : (job w margin copies pix statuses).outcome = .completed t) :
    (job w margin copies pix statuses).sends = planSends w margin copies.toNat pix := by
  obtain ⟨-, -, s, i, hs, -, hj⟩ := job_completed_inv h
  rw [hj]
  have := (exec_finished _ _ _ hs).1
  show sendsOf (s.events ++ _) = _
  rw [sendsOf_append, this, sendsOf_map_recv, ← sendActs_plan]
  simp [sendsOf]

/-- **完了したら**: 改ページ（`0c` 単独送信）の数＝COPIES、ジョブ環境と最終リセットは1回ずつ、
最終リセットは最後の送信。 -/
theorem job_completed_structure {w margin : Nat} {copies : Int} {pix : Array UInt8}
    {statuses : List (List UInt8)} {t : Trace}
    (h : (job w margin copies pix statuses).outcome = .completed t) :
    let r := job w margin copies pix statuses
    (r.sends.filter (· == formFeed)).length = copies.toNat ∧
      (r.sends.filter (· == header w margin)).length = 1 ∧
      (r.sends.filter (· == resetCmd)).length = 1 ∧
      r.sends.getLast? = some resetCmd ∧
      r.sends.head? = some (header w margin) := by
  intro r
  have hs : r.sends = planSends w margin copies.toNat pix := job_completed_sends h
  rw [hs]
  exact ⟨planSends_formFeed_count .., planSends_header_count .., (planSends_reset ..).1,
    (planSends_reset ..).2, rfl⟩

/-- 完了したジョブの遷移記録に同じ値の連続はなく、16件以下。 -/
theorem job_completed_trace {w margin : Nat} {copies : Int} {pix : Array UInt8}
    {statuses : List (List UInt8)} {t : Trace}
    (h : (job w margin copies pix statuses).outcome = .completed t) : t.Inv := by
  obtain ⟨-, -, s, i, -, hdone, -⟩ := job_completed_inv h
  exact (completionFrom_inv _ _ _ _ Trace.empty_inv).1 i t hdone

/-- 完了したジョブでは、完了待ちの中で（最終リセットの後に）ST=1/2 の応答を受けている。 -/
theorem job_completed_busy {w margin : Nat} {copies : Int} {pix : Array UInt8}
    {statuses : List (List UInt8)} {t : Trace}
    (h : (job w margin copies pix statuses).outcome = .completed t) :
    ∃ s i, exec (plan w margin copies.toNat pix) ⟨statuses, Trace.empty, [], 0⟩ = .finished s ∧
      (∃ (j : Nat) (c : List UInt8), j < i ∧ s.statuses[j]? = some c ∧ (st c = 1 ∨ st c = 2)) ∧
      (∃ b, s.statuses[i]? = some b ∧ runtimeStatus b = .ok 0) := by
  obtain ⟨-, -, s, i, hs, hdone, -⟩ := job_completed_inv h
  obtain ⟨-, ⟨b, hb, hok⟩, -, hbusy⟩ := completionFrom_done _ _ _ _ _ _ hdone
  simp only [Nat.sub_zero] at hb hbusy
  refine ⟨s, i, hs, ?_, b, hb, hok⟩
  rcases hbusy with hb | hb
  · cases hb
  · exact hb

/-- ジョブの出来事の列では、最後の出来事以外はすべて受理された応答か送信である。 -/
theorem job_events_good (w margin : Nat) (copies : Int) (pix : Array UInt8)
    (statuses : List (List UInt8)) :
    AllGoodButLast (job w margin copies pix statuses).events := by
  unfold job
  split
  · intro j e he; simp at he
  · split
    · intro j e he; simp at he
    · unfold runPlan
      have hg := exec_good (plan w margin copies.toNat pix) ⟨statuses, Trace.empty, [], 0⟩
        (by intro e he; simp at he)
      split
      · rename_i o s hs
        exact hg.2 o s hs
      · rename_i s hs
        have hev := hg.1 s hs
        split
        · rename_i i t hdone
          obtain ⟨-, -, hgood, -⟩ := completionFrom_done _ _ _ _ _ _ hdone
          apply AllGood.butLast
          apply hev.append
          intro e he
          obtain ⟨b, hb, rfl⟩ := List.mem_map.mp he
          obtain ⟨j, hj, hbj⟩ := List.getElem_of_mem hb
          simp only [List.length_take] at hj
          refine hgood j b (by omega) ?_
          rw [← hbj, List.getElem_take]; simp
        · rename_i i e herr
          obtain ⟨-, hlt, hgood⟩ := completionFrom_err _ _ _ _ _ _ herr
          simp only [Nat.sub_zero] at hlt hgood
          intro j ev hev' hj
          simp only [List.length_append, List.length_map, List.length_take] at hj
          by_cases hjl : j < s.events.length
          · rw [List.getElem?_append_left hjl] at hev'
            exact hev ev (List.mem_of_getElem? hev')
          · rw [List.getElem?_append_right (by omega), List.getElem?_map,
              List.getElem?_take] at hev'
            split at hev'
            · rename_i hlt'
              cases hsj : s.statuses[j - s.events.length]? with
              | none => rw [hsj] at hev'; cases hev'
              | some c =>
                rw [hsj] at hev'
                simp only [Option.map_some, Option.some.injEq] at hev'
                subst hev'
                exact hgood _ c (by omega) hsj
            · cases hev'
        · rename_i t hpend
          have hgood := completionFrom_pending _ _ _ _ _ hpend
          apply AllGood.butLast
          apply hev.append
          intro e he
          obtain ⟨b, hb, rfl⟩ := List.mem_map.mp he
          exact hgood b hb

/-- **ER≠0 の応答を受けたら、それ以降に送信しない**（それ以降の出来事が何もない）。
より強く、送信後の状態検査で拒否される応答（形式違反・ST>5 を含む）はすべて最後の出来事。 -/
theorem job_stops_after_rejected (w margin : Nat) (copies : Int) (pix : Array UInt8)
    (statuses : List (List UInt8)) (pre post : List Event) (b : List UInt8)
    (h : (job w margin copies pix statuses).events = pre ++ Event.recv b :: post)
    (hb : ¬ Good b) : post = [] := by
  have hg := job_events_good w margin copies pix statuses
  rw [h] at hg
  cases post with
  | nil => rfl
  | cons p ps =>
    exfalso
    apply hb
    exact hg pre.length (Event.recv b) (by simp) (by simp)

theorem job_no_send_after_device_error (w margin : Nat) (copies : Int) (pix : Array UInt8)
    (statuses : List (List UInt8)) (pre post : List Event) (b : List UInt8)
    (h : (job w margin copies pix statuses).events = pre ++ Event.recv b :: post)
    (her : er b ≠ 0) : post = [] ∧ sendsOf post = [] := by
  have := job_stops_after_rejected w margin copies pix statuses pre post b h (not_good_of_er her)
  subst this
  exact ⟨rfl, rfl⟩

/-- 枚数・寸法の検査に失敗したら何も送らない。 -/
theorem job_invalid_no_send (w margin : Nat) (copies : Int) (pix : Array UInt8)
    (statuses : List (List UInt8))
    (h : ¬ ((1 ≤ copies ∧ copies ≤ 20) ∧ (1 ≤ (w : Int) ∧ (w : Int) ≤ 1417))) :
    job w margin copies pix statuses = ⟨.err 2, 0, []⟩ := by
  unfold job
  by_cases hc : 1 ≤ copies ∧ copies ≤ 20
  · have hd : ¬ (1 ≤ (w : Int) ∧ (w : Int) ≤ 1417 ∧ (256 : Int) = 256) := by
      intro hd; exact h ⟨hc, hd.1, hd.2.1⟩
    rw [(Dimensions.copies_ok_iff copies).mpr hc]
    simp only
    rw [Dimensions.dimensions_err _ _ hd]
  · rw [Dimensions.copies_err copies hc]

end Tepra.Job
