import FeatherweightSober.Examples

/-!
# 置く先の寿命で決める domain の置き場（チャネルのペイロード・domain の状態）

domain を持つ値は、置く先（チャネルを作った region・domain の家）より長く生きる家を持つときだけ置ける。
捕捉の無い値（nil）には制限が掛からない。
-/
namespace FS.Examples
open FS Expr

/-- 同じ scope の domain をチャネルで送り、受けた側で入る（7 を読む） -/
def exHomeChan : Expr :=
  block (scope .int (letE (Expr.dnew 0 (lit 7) .int) (letE (newch 0 1 (.dom 0 .int))
    (letE (send (fst (var 0)) (var 1)) (ifnil (recv (snd (var 1))) (lit 0)
      (letE (denter .int (var 0)) (letE (dexit (var 1) (lit 9)) (var 1))))))))
example : typecheck [] ∅ [] 0 0 0 [] [] exHomeChan = some (sty .int) := by native_decide
example : taskDone (runAny [] false 300 (loadT exHomeChan) (oraK [[]])).1 =
    Option.some (inl (.union .unit .int) (lit 7)) := by native_decide

/-- 内側の scope で作った domain を、外のチャネルへ送る（ペイロードの家 = h） -/
def exHomeOut (r h : Nat) (v : Expr) : Expr :=
  block (scope .unit (letE (newch r 1 (.opt (.dom h .int)))
    (letE (scope .unit (letE (Expr.dnew 2 (lit 7) .int) (send (fst (var 2)) v))) triv)))
-- 外のチャネルの家（0）を越える家（2）のペイロードは作れない。家 0 と偽っても、送る値の型が合わない
example : typecheck [] ∅ [] 0 0 0 [] [] (exHomeOut 0 2 (Expr.some (var 0))) = none := by native_decide
example : typecheck [] ∅ [] 0 0 0 [] [] (exHomeOut 0 0 (Expr.some (var 0))) = none := by native_decide
-- 捕捉の無い値は、内側の scope からでも送れる
example : typecheck [] ∅ [] 0 0 0 [] [] (exHomeOut 0 0 (Expr.nil (.dom 0 .int))) = some (sty .unit) := by native_decide

/-- 外の domain を、内側の scope のチャネルへ送る（ann で家をチャネルの家まで緩める） -/
def exHomeIn : Expr :=
  block (scope .int (letE (Expr.dnew 0 (lit 7) .int) (letE (newch 1 1 (.dom 1 .int))
    (letE (send (fst (var 0)) (ann (var 1) (.dom 1 .int))) (ifnil (recv (snd (var 1))) (lit 0)
      (letE (denter .int (var 0)) (letE (dexit (var 1) (lit 9)) (var 1))))))))
example : typecheck [] ∅ [] 0 0 0 [] [] exHomeIn = some (sty .int) := by native_decide
example : taskDone (runAny [] false 300 (loadT exHomeIn) (oraK [[]])).1 =
    Option.some (inl (.union .unit .int) (lit 7)) := by native_decide

/-- domain の状態に、同じ家の domain を入れる。出してから入る -/
def exHomeState : Expr :=
  block (scope .int (letE (Expr.dnew 0 (lit 7) .int) (letE (Expr.dnew 0 (nil (.dom 0 .int)) (.opt (.dom 0 .int)))
    (letE (denter (.opt (.dom 0 .int)) (var 0)) (letE (dexit (var 1) (Expr.some (var 2)))
      (letE (denter (.opt (.dom 0 .int)) (var 2)) (letE (dexit (var 3) (var 0))
        (ifnil (var 1) (lit 0) (letE (denter .int (var 0)) (letE (dexit (var 1) (lit 9)) (var 1)))))))))))
example : typecheck [] ∅ [] 0 0 0 [] [] exHomeState = some (sty .int) := by native_decide

/-- 内側の scope の domain を、外の domain の状態へ入れる -/
def exHomeStateOut (v : Expr) : Expr :=
  block (scope .unit (letE (Expr.dnew 0 (nil (.dom 0 .int)) (.opt (.dom 0 .int)))
    (letE (scope .unit (letE (Expr.dnew 2 (lit 7) .int)
      (letE (denter (.opt (.dom 0 .int)) (var 2)) (dexit (var 3) v)))) triv)))
example : typecheck [] ∅ [] 0 0 0 [] [] (exHomeStateOut (Expr.some (var 1))) = none := by native_decide
example : typecheck [] ∅ [] 0 0 0 [] [] (exHomeStateOut (nil (.dom 0 .int))) = some (sty .unit) := by native_decide

/-- 端点を、ペイロードの家より長く生きる scope の子へ渡す（var 0 = 内の札・var 1 = 外の札） -/
def exHomeGive (outer : Bool) : Expr :=
  block (scope .unit (letE (scope .unit (letE (newch 2 1 (.dom 2 .int))
    (letE (spawn (if outer then var 2 else var 1) (fst (var 0)) triv) triv))) triv))
example : typecheck [] ∅ [] 0 0 0 [] [] (exHomeGive false) = some (sty .unit) := by native_decide
example : typecheck [] ∅ [] 0 0 0 [] [] (exHomeGive true) = none := by native_decide

/-- 内側の scope の中で、外の家（region 0）のチャネル・domain を、内側の domain（家 2）を入れる型で作る（家の条件だけが断る形） -/
def exHomeNewch (h : Nat) : Expr :=
  block (scope .unit (letE (scope .unit (letE (Expr.dnew 2 (lit 7) .int) (letE (newch 0 1 (.opt (.dom h .int))) triv))) triv))
example : typecheck [] ∅ [] 0 0 0 [] [] (exHomeNewch 0) = some (sty .unit) := by native_decide
example : typecheck [] ∅ [] 0 0 0 [] [] (exHomeNewch 2) = none := by native_decide
def exHomeDnew (r : Nat) : Expr :=
  block (scope .unit (letE (scope .unit (letE (Expr.dnew 2 (lit 7) .int)
    (letE (Expr.dnew r (Expr.some (var 0)) (.opt (.dom 2 .int))) triv))) triv))
example : typecheck [] ∅ [] 0 0 0 [] [] (exHomeDnew 2) = some (sty .unit) := by native_decide
example : typecheck [] ∅ [] 0 0 0 [] [] (exHomeDnew 0) = none := by native_decide

/-- 登録する関数 add(reg, h): 受けた domain の状態を、受けた値に置き換える。家はどちらも呼び手の空間（region 0） -/
def homeAdd : Defs :=
  [{ param := .prod (.dom 0 (.opt (.dom 0 .int))) (.opt (.dom 0 .int)), ret := .unit,
     body := letE (denter (.opt (.dom 0 .int)) (fst (var 0))) (dexit (fst (var 1)) (snd (var 1))) }]
example : checkDefs homeAdd = true := by native_decide

/-- 外の domain d（家 0）を作り、登録先 reg（家 r・状態の中の家も r）へ、呼び出しの家 a で add する -/
def exHomeAdd (r a : Nat) (v : Expr) : Expr :=
  block (scope .unit (letE (Expr.dnew 0 (lit 7) .int) (letE (Expr.dnew r (nil (.dom r .int)) (.opt (.dom r .int)))
    (letE (call a 0 [] (pair (var 0) v)) triv))))
example : typecheck homeAdd ∅ [] 0 0 0 [] [] (exHomeAdd 0 0 (Expr.some (var 1))) = some (sty .unit) := by native_decide
example : typecheck homeAdd ∅ [] 0 0 0 [] [] (exHomeAdd 1 1 (Expr.some (var 1))) = some (sty .unit) := by native_decide
-- 登録先の家を内側へ緩めて呼ぶことはできない（状態の中の家が正確に一致しない）
example : typecheck homeAdd ∅ [] 0 0 0 [] [] (exHomeAdd 0 1 (Expr.some (var 1))) = none := by native_decide

/-- 内側の scope の domain を、外の登録先へ add する -/
def exHomeAddOut (a : Nat) (v : Expr) : Expr :=
  block (scope .unit (letE (Expr.dnew 0 (nil (.dom 0 .int)) (.opt (.dom 0 .int)))
    (letE (scope .unit (letE (Expr.dnew 2 (lit 7) .int) (call a 0 [] (pair (var 2) v)))) triv)))
example : typecheck homeAdd ∅ [] 0 0 0 [] [] (exHomeAddOut 0 (Expr.some (var 0))) = none := by native_decide
example : typecheck homeAdd ∅ [] 0 0 0 [] [] (exHomeAddOut 2 (Expr.some (var 0))) = none := by native_decide
example : typecheck homeAdd ∅ [] 0 0 0 [] [] (exHomeAddOut 0 (nil (.dom 0 .int))) = some (sty .unit) := by native_decide

end FS.Examples
