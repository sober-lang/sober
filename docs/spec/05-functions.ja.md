# 5. 関数

日本語

[目次](README.ja.md)

関数は自由関数だけ（メソッドは無い）。振る舞いを渡すときは関数型の仮引数か、関数型のフィールドを持つstruct（辞書）を明示して渡す。

## 5.1 関数とラムダ

F-1. メソッド（レシーバつきのfunc）・interface・型クラスは無い。ドット記法の代わりに `|>`、ディスパッチの代わりに関数型のフィールドを持つstruct（辞書）を明示して渡す。
例: [`examples/fnvalue.sober`](../../examples/fnvalue.sober)・[`examples/constdict.sober`](../../examples/constdict.sober)
拒否: [`examples/func_neg_method.sober`](../../examples/func_neg_method.sober)
決定: [language.md 3節](../language.md)

F-2. 結果を持つfuncの本体は `return` で値を返す — 本体の末尾の式は戻り値にならない（末尾が `panic` 以外の呼び出しの式文なら専用の診断で拒否）。結果の無いfuncの本体の末尾の式文の値は捨てる。
例: [`examples/stmt_tail_call.sober`](../../examples/stmt_tail_call.sober)
拒否: [`examples/func_neg_noreturn.sober`](../../examples/func_neg_noreturn.sober)・[`examples/func_neg_tailcall.sober`](../../examples/func_neg_tailcall.sober)
決定: [syntax.md決定9](../syntax.md)

F-3. ラムダは `x => e`・`(x, y) => e`・`(x T, y U) => e`・`() => e` の形で、本体は式かブロック（最後の式が値）。結果の型は書かない（期待型から決まる）。関数リテラル `func(x int) int { … }` は無い。
例: [`examples/inline.sober`](../../examples/inline.sober)・[`examples/generic_infer_lambda.sober`](../../examples/generic_infer_lambda.sober)
決定: [syntax.md決定1](../syntax.md)

F-4. 匿名の関数型の仮引数（`f func(int) int`）を持つ関数は、呼び出し点に展開される。そこに渡したラムダの本体の `return` は、ラムダを書いた名前つきの関数から戻る（非局所のreturn）。ラムダの本体の `break` / `continue` はラムダの外へ届かない。
例: [`examples/inline.sober`](../../examples/inline.sober)・[`examples/for_stmt.sober`](../../examples/for_stmt.sober)
決定: [language.md 8節](../language.md)

F-5. 匿名の関数型の仮引数を持つ関数は、直接にも相互にも再帰できない。
拒否: [`examples/func_neg_recursive_fnparam.sober`](../../examples/func_neg_recursive_fnparam.sober)
決定: [language.md 8節](../language.md)

F-6. 匿名の関数型の仮引数には名前つきの関数も渡せる（同じ数の仮引数のラムダとして扱う）。仮引数の数の違う関数・mut仮引数の位置が関数型と違う関数は渡せない（V-7）。
例: [`examples/fnval_err.sober`](../../examples/fnval_err.sober)
拒否: [`examples/fnarg_arity.sober`](../../examples/fnarg_arity.sober)・[`examples/fnarg_mut.sober`](../../examples/fnarg_mut.sober)
決定: [language.md 25節](../language.md)

## 5.2 関数値とクロージャ

F-7. 関数型のフィールドを持つstructは辞書で、フィールドの関数値を `d.f(x)` と呼ぶ（間接呼び出し）。フィールドには名前つきの関数もラムダも置ける。
例: [`examples/fnvalue.sober`](../../examples/fnvalue.sober)
決定: [language.md 3節・25節](../language.md)

F-8. トップレベルのconstに辞書を置ける（`const IntOrd = Ord[int]{less: (a, b) => a < b}`）。フィールドには閉じたラムダと名前つきの関数の参照・入れ子の辞書を置ける。const式の中で関数は呼べない（ラムダの本体は呼ばれたときに走るので呼べる）。辞書を含む組み立てのconst（3章V-3）は参照するたびに組み立て直す — 同一性（アドレスの比較）は保証せず、struct・sliceは参照のたびに大きさに比例する費用を払う（熱いループでは一度束縛して使う）。
例: [`examples/constdict.sober`](../../examples/constdict.sober)・[`examples/tour_04_types.sober`](../../examples/tour_04_types.sober)・[`examples/closure_const_field.sober`](../../examples/closure_const_field.sober)
拒否: [`examples/const_neg_call.sober`](../../examples/const_neg_call.sober)
決定: [language.md 25節](../language.md)

F-9. 値の位置に置いたラムダはクロージャになる。値の位置は次のとおり。名前つき関数型の仮引数・結果（多値の結果の各位置も）。structとunionのvariantの関数型のフィールドと、そのoption（`F?`）のフィールド（総称のstructとunionは型引数を代入した型で見る）。`[]F`・`map[K]F` の要素（slice / mapのリテラルの要素）。総称関数の型パラメータの型（TとT?）の仮引数で、型引数を明示したとき（`id[H](incr)`）か、他の実引数から型引数が名前つき関数型と決まるとき。名前つき関数型が現れる位置は、匿名の関数型の仮引数と結果の中でも値の位置（展開される関数の仮引数 `p func(h H) int` への `p(incr)` のincr、`p func(n int) H` へ渡すラムダの本体）。匿名の関数型の仮引数そのものは値の位置でない（F-4の展開）。値にできる名前つき関数型は、仮引数・結果に値にできる名前つき関数型を値の位置で持ってよい（自分自身も。`type State func(n int) State`）。ジェネリックな名前つき関数型と匿名の関数型のsliceの要素は値の位置でない。匿名の関数型のフィールドのクロージャを値の呼び出しの借りの実引数へそのまま渡すと、ラムダ `(…) => x.f(…)` に変換して渡す。クロージャは作成点のimmの値をコピーして捕捉する（後で元の変数が変わっても見えない）。値の位置のラムダの中の値の位置のラムダは、外側のラムダの仮引数と束縛も捕捉でき、外側はそのクロージャを作るのに要る値を捕捉する。クロージャは仮引数・結果・フィールドとして関数の境界を越えられる。
例: [`examples/closure_field_capture.sober`](../../examples/closure_field_capture.sober)・[`examples/closure_param.sober`](../../examples/closure_param.sober)・[`examples/closure_result.sober`](../../examples/closure_result.sober)・[`examples/closure_field_opt.sober`](../../examples/closure_field_opt.sober)・[`examples/closure_def_capture.sober`](../../examples/closure_def_capture.sober)・[`examples/closure_anon_field.sober`](../../examples/closure_anon_field.sober)・[`examples/borrow_anon_field_eta.sober`](../../examples/borrow_anon_field_eta.sober)・[`examples/fnval_slice.sober`](../../examples/fnval_slice.sober)・[`examples/type_recursive_state.sober`](../../examples/type_recursive_state.sober)・[`examples/fn_value_multi_result.sober`](../../examples/fn_value_multi_result.sober)・[`examples/fn_value_nested_capture.sober`](../../examples/fn_value_nested_capture.sober)・[`examples/union_anon_fn_field.sober`](../../examples/union_anon_fn_field.sober)・[`examples/generic_fn_value_field.sober`](../../examples/generic_fn_value_field.sober)・[`examples/generic_fn_value_targ.sober`](../../examples/generic_fn_value_targ.sober)・[`examples/generic_fn_value_infer.sober`](../../examples/generic_fn_value_infer.sober)・[`examples/fn_value_lambda_region.sober`](../../examples/fn_value_lambda_region.sober)・[`examples/fn_value_lambda_body.sober`](../../examples/fn_value_lambda_body.sober)
拒否: [`examples/fnval_slice_neg_anon.sober`](../../examples/fnval_slice_neg_anon.sober)・[`examples/fnval_slice_neg_generic.sober`](../../examples/fnval_slice_neg_generic.sober)
決定: [language.md 25節](../language.md)

F-10. 値の位置のラムダはmutの束縛と同一性の型（taskのScope・Handle・端点、net.Connなど）を捕捉できず、本体に `return` を書けない（定義した関数より長く生きうる）。domain（とdomainを持つ値）は、宣言に `@scoped` を付けた名前つきの関数型（12章A-24）の値だけが捕捉できる。
例: [`examples/lambda_capture_result.sober`](../../examples/lambda_capture_result.sober)
拒否: [`examples/closure_field_cap_mut.sober`](../../examples/closure_field_cap_mut.sober)・[`examples/closure_field_cap_identity.sober`](../../examples/closure_field_cap_identity.sober)・[`examples/closure_field_return.sober`](../../examples/closure_field_return.sober)
決定: [language.md 8節・25節](../language.md)

F-11. 値の位置に置けるのは、ラムダ・名前つきの関数・同じ型のクロージャの値だけ。局所に束縛した名前つきの関数（`f := dbl; R{g: f}`）は置けない。
例: [`examples/closure_param.sober`](../../examples/closure_param.sober)
拒否: [`examples/closure_bound_named_fn.sober`](../../examples/closure_bound_named_fn.sober)・[`examples/closure_bound_named_fn_nocap.sober`](../../examples/closure_bound_named_fn_nocap.sober)・[`examples/closure_anon_field_bound.sober`](../../examples/closure_anon_field_bound.sober)・[`examples/fn_local_value_neg.sober`](../../examples/fn_local_value_neg.sober)
決定: [language.md 25節](../language.md)

F-24. 名前つき関数型への変換 `W(e)`（`p.W(e)` も）は、eをWの値の位置に置いたもの。eはラムダ・名前つきの関数・Wの値で、結果はWの値。値の位置（型がWかW?の束縛・sliceとmapの要素、structの関数型のフィールド）への代入 `x = e` では、eの末尾（ブロックの末尾の式・if式の分岐の末尾）のラムダと名前つきの関数を、その場所の値の位置に置く（Wの場所は `W(…)` と同じ。フィールドは匿名の関数型でもよい）。値の呼び出しの実引数（呼び先が束縛・フィールド・添字・呼び出しの結果）に置いた名前つきの関数も同じく値になる。値にできない名前つき関数型（型パラメータを持つ）への変換と、別の名前つき関数型の値の変換（F-12）は拒否する。
例: [`examples/fn_type_conv.sober`](../../examples/fn_type_conv.sober)
拒否: [`examples/fn_type_conv_neg.sober`](../../examples/fn_type_conv_neg.sober)・[`examples/fn_type_conv_generic_neg.sober`](../../examples/fn_type_conv_generic_neg.sober)
決定: [language.md 25節](../language.md)

F-12. 名前つき関数型（`type Fetcher func(int) string`）はnominal — 形の同じ別の名前つき関数型どうしは互換でない（2章T-34）。関数型の仮引数の名前は型の同一性に入らない。
拒否: [`examples/nominal_fn.sober`](../../examples/nominal_fn.sober)
決定: [language.md 14節・32節](../language.md)

## 5.3 借りの関数型仮引数

F-13. 値にできる名前つき関数型（`type Stream func(emit func([]byte) error?) error?`）の匿名の関数型の仮引数（emit）は「借り」。借りの値はその呼び出しの間だけ使える — 呼ぶ・借りの位置（展開される関数の匿名の関数型の仮引数・値の呼び出しの借りの実引数）へ渡す・展開のラムダや文形forの本体に捕捉する、だけ。束縛・フィールドへの格納・return・値の位置のラムダへの捕捉・子taskへの捕捉は拒否する。
例: [`examples/borrow_stream.sober`](../../examples/borrow_stream.sober)・[`examples/borrow_forward.sober`](../../examples/borrow_forward.sober)・[`examples/borrow_cross_f.sober`](../../examples/borrow_cross_f.sober)
拒否: [`examples/borrow_neg_bind.sober`](../../examples/borrow_neg_bind.sober)・[`examples/borrow_neg_store.sober`](../../examples/borrow_neg_store.sober)・[`examples/borrow_neg_return.sober`](../../examples/borrow_neg_return.sober)・[`examples/borrow_neg_valcap.sober`](../../examples/borrow_neg_valcap.sober)・[`examples/borrow_neg_spawn.sober`](../../examples/borrow_neg_spawn.sober)
決定: [language.md 25節](../language.md)

F-14. 借りの位置のラムダは同一性の型を捕捉してよい（寿命が呼び出しの内側に収まる）。借りの位置かどうかは呼び先の本体で決まる — 仮引数を呼ぶ・借りの位置へ渡すだけの関数の仮引数は借りの位置で、子taskへ渡す仮引数（`net.Serve` のhandler）は借りの位置でない。
例: [`examples/borrow_inline_conn.sober`](../../examples/borrow_inline_conn.sober)
拒否: [`examples/borrow_neg_spawn_callee.sober`](../../examples/borrow_neg_spawn_callee.sober)・[`examples/borrow_pkg_neg.sober`](../../examples/borrow_pkg_neg.sober)
決定: [language.md 25節](../language.md)

F-15. 借りの位置のラムダの中では、囲む展開される関数の匿名の関数型の仮引数を呼べる。流れてくる実引数はラムダ（名前つきの関数を含む）か、囲む関数の同じ種類の仮引数の転送に限り、その実引数のラムダがmutを捕捉していれば拒否する。値の位置のクロージャの中では呼べない。
例: [`examples/borrow_pend.sober`](../../examples/borrow_pend.sober)
拒否: [`examples/borrow_pend_mut.sober`](../../examples/borrow_pend_mut.sober)・[`examples/borrow_pend_value.sober`](../../examples/borrow_pend_value.sober)
決定: [language.md 25節](../language.md)

F-16. 展開されないラムダは、mutの束縛を捕捉できない。値の位置のラムダ（F-10）と、値の呼び出しの借りの実引数のラムダ（F-13）がこれに当たる。mutの束縛を捕捉できるのは、呼び出しの点へ展開されるラムダだけ — 展開される関数の匿名の関数型の仮引数へ渡すラムダと、局所の名前に束縛したラムダ（F-23）。展開されたラムダの本体の書き込みは、その場に書いた書き込みと同じ。値の呼び出しで状態を呼び出しをまたいで更新するなら、呼び手が持って関数型のmut仮引数で渡す（3章V-7）。借りの実引数のラムダは関数値（クロージャ）を持つ値も捕捉できる。ラムダの仮引数のうちmut仮引数の位置のものは、本体の中ではmut仮引数としてfreezeの規則（3章V-8・V-9）に数え、中身をfreezeできない。
例: [`examples/borrow_mut_count.sober`](../../examples/borrow_mut_count.sober)・[`examples/borrow_mut_state.sober`](../../examples/borrow_mut_state.sober)・[`examples/borrow_mut_deep.sober`](../../examples/borrow_mut_deep.sober)・[`examples/borrow_mut_param.sober`](../../examples/borrow_mut_param.sober)・[`examples/borrow_mut_store.sober`](../../examples/borrow_mut_store.sober)
拒否: [`examples/borrow_mut_neg_capture.sober`](../../examples/borrow_mut_neg_capture.sober)・[`examples/borrow_mut_neg_value.sober`](../../examples/borrow_mut_neg_value.sober)・[`examples/borrow_mut_neg_frozen.sober`](../../examples/borrow_mut_neg_frozen.sober)・[`examples/borrow_mut_neg_freeze_body.sober`](../../examples/borrow_mut_neg_freeze_body.sober)
決定: [language.md 17節・25節](../language.md)

F-22. func宣言の仮引数は省略可の匿名関数型 `(func(…) R)?` を持てる。実引数は `nil`（省略を含む — F-18）・ラムダ・名前つきの関数・囲む関数の同じ種類の仮引数に限り、有る / 無いは呼び出し点ごとに字面で決まる。本体の中では、呼ぶことと省略可でない関数型の仮引数への転送を `if p != nil { … }` の分岐（`if p == nil` のelse）の中でだけ書け、その分岐の中のpは匿名の関数型の仮引数（借り — F-13〜F-15）として扱う。nilと比べる・省略可の仮引数へ転送する以外の使用（束縛・格納・return）は書けない。pを渡さない呼び出し点のコードは、pの仮引数が無い関数と同じになる（`p != nil` の分岐は呼び出し点ごとに畳まれる）。省略可の匿名関数型はfunc宣言の仮引数の外（名前つき関数型の中・structのフィールド・結果・ラムダの仮引数）には書けず、括弧の無い `func(…) R?` は「結果が `R?` の関数」と紛れるので省略可の形としては拒否する。
例: [`examples/optfn.sober`](../../examples/optfn.sober)・[`examples/optfn_errors.sober`](../../examples/optfn_errors.sober)
拒否: [`examples/optfn_neg_bare.sober`](../../examples/optfn_neg_bare.sober)・[`examples/optfn_neg_field.sober`](../../examples/optfn_neg_field.sober)・[`examples/optfn_neg_fntype.sober`](../../examples/optfn_neg_fntype.sober)・[`examples/optfn_neg_arg.sober`](../../examples/optfn_neg_arg.sober)・[`examples/optfn_neg_unguarded.sober`](../../examples/optfn_neg_unguarded.sober)・[`examples/optfn_neg_forward.sober`](../../examples/optfn_neg_forward.sober)・[`examples/optfn_neg_bind.sober`](../../examples/optfn_neg_bind.sober)・[`examples/optfn_neg_store.sober`](../../examples/optfn_neg_store.sober)・[`examples/optfn_neg_return.sober`](../../examples/optfn_neg_return.sober)・[`examples/optfn_neg_valcap.sober`](../../examples/optfn_neg_valcap.sober)・[`examples/optfn_neg_spawn.sober`](../../examples/optfn_neg_spawn.sober)
決定: [language.md 25節](../language.md)・[syntax.md決定7](../syntax.md)

F-23. ラムダは局所の名前に束縛できる（`f := (n int) => n + k`）。その名前は値でなく、使うたびに呼び出しの点へ展開される — 呼ぶ・匿名の関数型の仮引数へ渡す・展開されるラムダや文形forの本体の中で呼ぶ、だけを書け、別の名前への束縛・フィールドへの格納・return・名前つき関数型の仮引数や値の呼び出しの実引数へ渡す・値の位置のラムダの中で使う形は拒否する。展開なのでmutの束縛をそのまま捕捉でき（本数の縛りは無い）、更新は呼び手に見える。freezeの規則（3章V-8・V-9）では、本体の書きを呼び出しの点の書きとして数える。本体の名前は束縛の点で決まり、ラムダより後で宣言した名前は指せない。束縛は `mut` にできず、他の名前と同時には束縛できない。本体に `return`・`?`・ラムダの外のループへの `break` / `continue` は書けない（結果が `(T, error?)` なら `?` は呼び出しの側に書く）。仮引数の型は書いた型、書かなければ実引数の型。
例: [`examples/local_lambda.sober`](../../examples/local_lambda.sober)
拒否: [`examples/local_lambda_neg_value.sober`](../../examples/local_lambda_neg_value.sober)・[`examples/local_lambda_neg_named.sober`](../../examples/local_lambda_neg_named.sober)・[`examples/local_lambda_neg_capture.sober`](../../examples/local_lambda_neg_capture.sober)・[`examples/local_lambda_neg_return.sober`](../../examples/local_lambda_neg_return.sober)・[`examples/local_lambda_neg_try.sober`](../../examples/local_lambda_neg_try.sober)・[`examples/local_lambda_neg_later.sober`](../../examples/local_lambda_neg_later.sober)・[`examples/local_lambda_neg_mut.sober`](../../examples/local_lambda_neg_mut.sober)・[`examples/local_lambda_neg_frozen.sober`](../../examples/local_lambda_neg_frozen.sober)
決定: [language.md 8節・25節](../language.md)

## 5.4 ジェネリクス

F-17. 関数と型は型パラメータを持てる — `func f[T](…)`・`type Ord[T] struct {…}`・`type Opt[T] union {…}`。型パラメータに制約は書かない（振る舞いは辞書で渡す — F-1）。関数の型引数は値の実引数の型と、ラムダの実引数の結果の型から推論し、決まらなければ拒否する。明示するときは `f[int](x)`・`f[[]Item](x)`・`f[A, B](a, b)` と書き、型の位置で書ける型を全部書ける。個数は型パラメータの数と等しい。角括弧の前が関数の名前なら角括弧の中は型、値なら添字で、値の添字に型を書いた形は拒否する。ジェネリックunionのvariantのリテラルは型引数を明示し（`Some[int]{v: 3}`）、個数は宣言どおり。
例: [`examples/generic.sober`](../../examples/generic.sober)・[`examples/generic_field.sober`](../../examples/generic_field.sober)・[`examples/generic_infer.sober`](../../examples/generic_infer.sober)・[`examples/generic_infer_lambda.sober`](../../examples/generic_infer_lambda.sober)・[`examples/generic_union.sober`](../../examples/generic_union.sober)・[`examples/generic_type_args.sober`](../../examples/generic_type_args.sober)
拒否: [`examples/no_value_neg_generic.sober`](../../examples/no_value_neg_generic.sober)・[`examples/no_value_neg_spawn.sober`](../../examples/no_value_neg_spawn.sober)・[`examples/no_value_neg_update.sober`](../../examples/no_value_neg_update.sober)・[`examples/generic_type_args_neg_count.sober`](../../examples/generic_type_args_neg_count.sober)・[`examples/generic_type_args_neg_index.sober`](../../examples/generic_type_args_neg_index.sober)・[`examples/generic_union_arity.sober`](../../examples/generic_union_arity.sober)・[`examples/generic_union_noargs.sober`](../../examples/generic_union_noargs.sober)
決定: [language.md 3節・25節](../language.md)

F-25. 型引数には、チャネルと端点を持たず匿名の関数型でない、どの型も置ける（string・slice・map・struct、mutのコンテナを持つ型、名前つき関数型も）。関数の本体が型パラメータの値について次の性質を使うと、その性質を持たない型引数は拒否する。性質は本体から決まり、書かない。展開される関数とそうでない関数で、置ける型引数は同じ。性質と、それを求める本体の書き方は次の4つ。(1) mapのキーにできる（int・string・named int。2章T-27）: Tをmapのキーの型に置く。(2) mutのコンテナを持たない: Tの値をimmのslice・map・structに入れる、Tを要素に持つコンテナをfreezeする、Tの値を子のtaskに渡す・チャネルで送る・domainの状態に入れる、Tを返す。(3) domainを持たない: Tの値を子のtaskに渡す・チャネルで送る・domainの状態に入れる。`@scoped` の型（12章A-24）と、その値を持つ型は、捕捉の有無によらずdomainを持つと数える。Tを返すこととTを再帰型に置くことは、この性質を求めない（返した値と再帰型の値は、呼び手の側でdomainを持つ値の規則〔10章C-21〕に従う）。(4) regionを上げて読める: 仮引数のTを戻り値のTとして返す。
mapのキーにできる型は、mutのコンテナとdomainを持たず、regionを上げて読める。regionを上げて読める型は、mutのコンテナとdomainを持たない。判定は本体の書き方に依らない。同じ意味の本体は、同じ性質を使う。公開の総称関数の性質は.sobiの `@kind` に記録する（12章A-1）。
名前の関数・ラムダ・匿名の関数型の仮引数だけから型引数を推論すると匿名の関数型になるので、拒否する。値として渡す関数は名前つき関数型で書く（`id[H](incr)`・`id(H(incr))`）。
例: [`examples/generic_region_arg.sober`](../../examples/generic_region_arg.sober)・[`examples/generic_mut_arg.sober`](../../examples/generic_mut_arg.sober)・[`examples/generic_map_key.sober`](../../examples/generic_map_key.sober)
拒否: [`examples/generic_kind_neg.sober`](../../examples/generic_kind_neg.sober)・[`examples/generic_key_neg.sober`](../../examples/generic_key_neg.sober)・[`examples/generic_anon_fn_targ_neg.sober`](../../examples/generic_anon_fn_targ_neg.sober)・[`examples/generic_anon_fn_targ_lambda_neg.sober`](../../examples/generic_anon_fn_targ_lambda_neg.sober)
決定: [language.md 25節](../language.md)

## 5.5 名前つき引数

F-18. 呼び出しに名前つき引数を書ける（`f(x, sep: ",")`）— 位置の実引数が先・名前つきが後で、名前つきどうしは仮引数の宣言の順。省略できるのは型が `T?` の仮引数（省略可の匿名関数型 `(func(…) R)?` を含む — F-22）だけで、省略は `nil`。パイプの左辺の位置は穴 `_` で書く。名前つき引数を書けるのはfunc宣言の直接の呼び出しと、仮引数名を持つ名前つき関数型の値の呼び出しだけ（辞書のフィールドの関数値・ラムダの値は位置だけ）。
例: [`examples/named_args.sober`](../../examples/named_args.sober)・[`examples/named_fn_args.sober`](../../examples/named_fn_args.sober)
拒否: [`examples/named_args_missing.sober`](../../examples/named_args_missing.sober)・[`examples/named_args_order.sober`](../../examples/named_args_order.sober)・[`examples/named_args_positional.sober`](../../examples/named_args_positional.sober)・[`examples/named_args_unknown.sober`](../../examples/named_args_unknown.sober)・[`examples/named_args_pipe.sober`](../../examples/named_args_pipe.sober)・[`examples/named_args_nonfunc.sober`](../../examples/named_args_nonfunc.sober)・[`examples/named_fn_args_field.sober`](../../examples/named_fn_args_field.sober)・[`examples/named_fn_args_nonames.sober`](../../examples/named_fn_args_nonames.sober)
決定: [syntax.md決定7](../syntax.md)

F-19. 関数型の仮引数の名前は、全部つけるか全部つけないか。
拒否: [`examples/named_fn_type_mixed.sober`](../../examples/named_fn_type_mixed.sober)
決定: [syntax.md決定7](../syntax.md)

## 5.6 公開の境界

F-20. 匿名の関数型の仮引数は、公開の関数でも書ける。匿名の関数型の仮引数は借り（呼び出しの間だけ使い、格納も持ち出しもされない）なので、契約を書く場所が要らない。値として格納・返却する関数は名前つき関数型で宣言する。契約（`@errors` など）はその宣言に集まる。匿名の関数型の値は、仮引数（借り）・structとunionのvariantのフィールド・局所の束縛にだけ置ける。関数の結果・sliceとmapの要素・型引数には置けない。関数の結果に匿名の関数型を書いた宣言は、呼ばれなくても拒否する。
例: [`examples/errors_param.sober`](../../examples/errors_param.sober)・[`examples/borrow_stream.sober`](../../examples/borrow_stream.sober)・[`examples/io_chunks.sober`](../../examples/io_chunks.sober)
拒否: [`examples/fn_anon_result_neg.sober`](../../examples/fn_anon_result_neg.sober)・[`examples/generic_anon_fn_targ_neg.sober`](../../examples/generic_anon_fn_targ_neg.sober)
決定: [language.md 14節・25節](../language.md)

F-21. mutの仮引数も関数型の仮引数も持たない関数は、結果の型にmutの中身（mutのslice / map — structのフィールド・`T?` の中も、型引数を代入した後で）を持てない。mutの値は呼び手がゼロ値リテラルで作り、mutの実引数で渡す。checkとbuildの両方が拒否する。
例: [`examples/fn_ret_mut.sober`](../../examples/fn_ret_mut.sober)
拒否: [`examples/fn_ret_mut_neg.sober`](../../examples/fn_ret_mut_neg.sober)
決定: [language.md 26節](../language.md)
