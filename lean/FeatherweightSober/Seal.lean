import FeatherweightSober.Soundness

/-!
# 封の型の値の出どころ

宣言した package の外から見た封の型は、型パラメータと同じに扱う。外のコードを、封の型を型変数 α に置き換えて型付けできるなら、
その α の値は、外から渡された値か、α を返す関数の結果だけ。ここでは、渡された値が無い閉じたプログラムについて言う:
α の値は、どのスケジュールで走らせても現れない。失敗の側を `T?` で受けた値は nil だけ。

表層だけにある部分（外の封の型と型パラメータのゼロ値を、脱糖器が利用者の読める所に作らないこと）は、この定理の前提で、ここでは言わない。
-/
namespace FS

/-- 型変数の型を持つ閉じたプログラムは、値に着かない -/
theorem seal_no_value {Δ : Defs} {e v : Expr} {i ρ : Nat} {k : Kind} (hΔ : DefsOk Δ)
    (he : HasType Δ ∅ [] 0 0 0 [] [] e (.tvar i ρ k)) (πs : List (List Bool)) :
    taskDone (run Δ πs (loadT e) ∅).1 ≠ some v := by
  intro hd
  obtain ⟨Ξ', -, hty, -⟩ := run_preserve hΔ (loadT_typed he) chanOk_empty πs
  obtain ⟨hv, _, _, ht⟩ := taskDone_value hty hd
  exact canonical_tvar hv ht

/-- `T?` と、並べて返した値の組（`v, e := f()` を外で受けた形）を返すプログラムが値に着いたら、`T?` の側は nil -/
theorem seal_opt_nil {Δ : Defs} {e v : Expr} {i ρ : Nat} {k : Kind} {t : Ty} (hΔ : DefsOk Δ)
    (he : HasType Δ ∅ [] 0 0 0 [] [] e (.prod (.opt (.tvar i ρ k)) t)) (πs : List (List Bool))
    (hd : taskDone (run Δ πs (loadT e) ∅).1 = some v) :
    ∃ w, v = .pair (.nil (.tvar i ρ k)) w ∧ Value w := by
  obtain ⟨Ξ', -, hty, -⟩ := run_preserve hΔ (loadT_typed he) chanOk_empty πs
  obtain ⟨hv, _, _, ht⟩ := taskDone_value hty hd
  obtain ⟨a, w, rfl, ha, hw, hta, -⟩ := canonical_prod hv ht
  cases ha <;> cases hta
  · exact ⟨w, rfl, hw⟩
  · rename_i hx hy
    exact (canonical_tvar hx hy).elim

end FS
