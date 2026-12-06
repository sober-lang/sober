/-!
# 割り当ての検査器の仕様（レジスタの割り当ての作り直しの段階1。定義だけ）

割り当ての後の関数について、検査器（src/compiler/lower/racheck.sober）が確かめる性質を定義する。健全性（検査を通れば、場所の意味が
割り当て前の値の意味と一致する）の証明は後の段階で足す。

対象の形: 割り当ての後の関数を、ブロックの列と辺で表す。命令は「使用（値と、それを読む場所）・壊す場所・定義（値と、書く場所）」の3つだけを持つ。
辺は「仮引数のコピー（書き先・読み元・実引数・仮引数）」と「割れた値のコピー（書き先・読み元）」を並行に行う。場所と値は自然数で抽象する
（場所 = レジスタかフレームの番地。値 = 割り当て前の値の番号）。

状態 = 場所ごとに、そこにある値（`none` = 不明）。性質 `Valid` = 各ブロックの入りの状態の割り当てがあって、
- 入口の入りは、入口の状態より多くを主張しない
- どの辺でも、行き先の入りは、元の出に辺のコピーを掛けた状態より多くを主張しない
- どの使用でも、その点の状態で、使用の場所が使う値を持つ

検査器は、この割り当てのうち最大のもの（合流 = 場所ごとの一致・違えば不明）を前向きの不動点で計算する。
-/

namespace FS.RegCheck

abbrev Loc := Nat
abbrev Val := Nat

/-- 状態: 場所 → そこにある値（`none` = 不明） -/
abbrev RState := Loc → Option Val

/-- 割り当ての後の命令 -/
structure RIns where
  uses : List (Val × Loc)
  clob : List Loc
  def? : Option (Val × Loc)

/-- 辺の仮引数のコピー: 書き先・読み元（`none` = 使う点で作り直す定数）・実引数・仮引数 -/
structure PMove where
  dst : Loc
  src : Option Loc
  arg : Val
  param : Val

/-- 辺: 行き先・仮引数のコピー・割れた値のコピー（書き先・読み元） -/
structure REdge where
  to : Nat
  params : List PMove
  splits : List (Loc × Loc)

structure RBlock where
  ins : List RIns
  termUses : List (Val × Loc)
  succs : List REdge

structure RFunc where
  blocks : List RBlock
  entry : Nat
  init : RState

/-- s1 は s2 より多くを主張しない（s1 が値を言う場所では、s2 も同じ値を言う） -/
def Below (s1 s2 : RState) : Prop := ∀ l v, s1 l = some v → s2 l = some v

/-- 値 v を全部の場所から消す。v の新しい定義の点で、前の周の v のコピーを読ませない -/
def kill (s : RState) (v : Val) : RState := fun l => if s l = some v then none else s l

def clobber (s : RState) (ls : List Loc) : RState := fun l => if l ∈ ls then none else s l

def write (s : RState) (l : Loc) (v : Val) : RState := fun l' => if l' = l then some v else s l'

/-- 使用が成り立つ: 場所が使う値を持つ -/
def UsesOk (s : RState) (us : List (Val × Loc)) : Prop := ∀ u ∈ us, s u.2 = some u.1

/-- 命令の遷移（使用を読む → 壊す → 定義を書く） -/
def stepIns (s : RState) (i : RIns) : RState :=
  let s1 := clobber s i.clob
  match i.def? with
  | none => s1
  | some (v, l) => write (kill s1 v) l v

/-- ブロックの中の各命令の前の状態で使用が成り立ち、終わりの状態を返す -/
def runIns : RState → List RIns → RState
  | s, [] => s
  | s, i :: is => runIns (stepIns s i) is

def InsOk : RState → List RIns → Prop
  | _, [] => True
  | s, i :: is => UsesOk s i.uses ∧ InsOk (stepIns s i) is

/-- 仮引数のコピーが書く値: 読み元が実引数を持つ（か作り直す定数）なら仮引数 -/
def pval (s : RState) (m : PMove) : Option Val :=
  match m.src with
  | none => some m.param
  | some l => if s l = some m.arg then some m.param else none

/-- 辺のコピー。並行に行い、読みは全部元の状態から。仮引数は新しい定義なので、恒等でない実引数の仮引数のコピーを先に消す -/
def edgeOut (s : RState) (e : REdge) : RState :=
  let killed := e.params.foldl (fun t m => if m.arg = m.param then t else kill t m.param) s
  fun l =>
    match e.splits.reverse.find? (fun d => d.1 = l) with
    | some (_, src) => s src
    | none =>
      match e.params.reverse.find? (fun m => m.dst = l) with
      | some m => pval s m
      | none => killed l

/-- 割り当てが正しい: 入りの状態の割り当て `inS` があって、入口・辺・使用の条件が成り立つ -/
def Valid (f : RFunc) : Prop :=
  ∃ inS : Nat → RState,
    Below (inS f.entry) f.init ∧
    ∀ b (hb : b < f.blocks.length),
      let blk := f.blocks[b]
      InsOk (inS b) blk.ins ∧
      UsesOk (runIns (inS b) blk.ins) blk.termUses ∧
      ∀ e ∈ blk.succs, Below (inS e.to) (edgeOut (runIns (inS b) blk.ins) e)

end FS.RegCheck
