# std/arg

日本語

`import "std/arg"`

引数の範囲の違反を表す、stdで共通のpanicラベル。引数の範囲はコードの責任で、範囲の外の値を渡すのは呼び手の誤り（language.md 27節 — 到達 = バグ。byte(n)・xs[i]と同じ類）。外から来た値は、呼び手のコードが範囲に収めてから渡す。範囲の違反は、関数ごとに別のラベルを作らずにこのラベルで書く。使う所は全部 `arg.OutOfRange{` の綴りで現れるので、機械的に列挙できる。値の精錬の第2段で、checkが定数の範囲外をエラーにし、定数でない値には範囲への絞り込みを求める形に置き換える予定

## OutOfRange

```sober
type OutOfRange panic {
    name string
    value int
    lo int
    hi int
}
```

引数nameの値valueが、範囲 [lo, hi]（両端を含む）の外

```sober
panic(arg.OutOfRange{name: "memory", value: m, lo: 0, hi: 4294967296})
```
