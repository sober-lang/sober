# std/pool

日本語

`import "std/pool"`

スロットを使い回す資源のプール Pool[T]（region-domain-pool.md 2・4 節の最小形）。取り出しは Acquire、返却は同じブロックの直後の文で defer する — analyzer が局所照合で強制する:

```sober
mut p := pool.Pool[Buf]{}
h := pool.Acquire(mut p, Buf{})
defer pool.Release(mut p, h)
```

最小形の割り切り:
- ピン済み参照 `*T` は持たない（言語に無い）。中身は Get でコピーを読み、Set で書く
- 単一スレッド（task をまたいで共有しない）。T は loc-free（型引数の制約 — [language.md 25 節](../language.md)）
- Len は未返却の個数

## Handle

```sober
type Handle struct {
    idx int
    gen int
}
```

Pool のスロットを指すハンドル（index + 世代）。スロットの世代は偶数 = 空き・奇数 = 使用中で、Acquire と Release で 1 ずつ進む。返却・再利用された後の Handle は世代が合わず、Get は nil・Set は false・Release は何もしない

## Pool

```sober
type Pool[T] struct {
    slots mut []T
    gens mut []int
    free mut []int
    nfree int
    out int
}
```

スロットを使い回す資源のプール（ゼロ値 `pool.Pool[T]{}` が空の Pool）

## Acquire

```sober
@effects()
func Acquire[T](p mut Pool[T], v T) Handle
```

v を空きスロット（無ければ末尾に足す）に置き、そのスロットの Handle を返す

## Release

```sober
@effects()
func Release[T](p mut Pool[T], h Handle)
```

h のスロットを空きに戻す。h が古ければ（返却済み・再利用済み）何もしない

## Get

```sober
@effects()
func Get[T](p mut Pool[T], h Handle) T?
```

h のスロットの中身。h が古ければ nil（本当に消えたかもしれない場所にだけ現れる不在）

## Set

```sober
@effects()
func Set[T](p mut Pool[T], h Handle, v T) bool
```

h のスロットを v で置き換える。h が古ければ何もせず false

## Len

```sober
@effects()
func Len[T](p mut Pool[T]) int
```

未返却（Acquire したが Release していない）の個数

## Scratch

```sober
type Scratch struct {
    words mut []int
    tag int
    home Home?
}
```

世代タグつきの固定容量の作業域（region-domain-pool.md 4d節 — ワーカー局所のleaseのストレージに置ける容器）。項目は 0 以上 2^32 未満の int。Renew で「全部 0 に戻した」のと同じ観測になる — 中身を消さずに世代を 1 つ進めるだけ（O(1)）:

```sober
mut s := pool.Scratch{}
pool.NewScratch(mut s, 1024)
pool.Store(mut s, 3, 7)
pool.Renew(mut s)
pool.Load(mut s, 3)   // 0
```

形（zlibのheadの世代と同じ手）: 1ワード = (世代32ビット ‖ 値32ビット)。tag = 今の世代 \<\< 32で、読みはワード ^ tagの上位32ビットが0なら下位 32 ビット・違えば 0（前の世代の書き）。世代は 2^32 回で一周し、一周の Renew だけが本当に全部を消す（償却 0）。容量はNewScratchで1回だけ決める（leaseのストレージの大きさを宣言から導く — ウィンドウの中で伸ばさない）。添字の範囲外は列の添字と同じpanic

フィールド:

- `home` — 格納場所の住所（leaseのウィンドウで付けたときだけ・nil = 付けていない）。Renewは進めたtagを格納場所へ書き戻す（書き戻さないと次のウィンドウのLeaseAttachが同じtagを配り、ウィンドウの中のRenewの後の書きが次のウィンドウに見える。約束「ウィンドウのたびに新しい値」の破れ）

## Home

```sober
type Home struct {
    blk []int
    off int
    seal homeSeal
}
```

格納場所の住所（LeaseAttachだけが作る封の型。外で書いた住所でRenewが格納場所の外へ書く事を防ぐ）: blk = ストレージ・off = エリアのtagのワードの位置

## NewScratch

```sober
@effects(panic)
func NewScratch(s mut Scratch, n int)
```

容量0のsを容量n・全部0にする（容量は1回だけ — 容量のあるsに呼ぶとpanic(ScratchSized{}): leaseのウィンドウの中でストレージを作り直すと、新しい列が task の region に取られて長命のストレージから宙吊りになる — region-domain-pool.md 4d 節）

## Cap

```sober
@effects()
func Cap(s mut Scratch) int
```

s の項目の数（NewScratch の n）

## Load

```sober
@effects()
func Load(s mut Scratch, i int) int
```

s の i 番目の値（今の世代で Store していなければ 0）

## Store

```sober
@effects(panic)
func Store(s mut Scratch, i int, v int)
```

s の i 番目を v にする。v が 0〜2^32−1 の外なら panic(arg.OutOfRange{name: "v", …})（呼び手の契約違反 — [language.md 27 節](../language.md)）

## Renew

```sober
@effects()
func Renew(s mut Scratch)
```

s の全部の項目を 0 に戻す（世代を 1 つ進める — 2^32 回目の一周だけ本当に消す）

## LoadRaw

```sober
@effects()
func LoadRaw(s mut Scratch, i int) int
```

sのi番目のワードをそのまま読む（生のアクセサ — 世代に触れない。毎アクセスの世代の検査〔xor・上位の判定〕を払わない代わりに、鮮度は呼び手が持つ: 読む添字は RenewDense で 0 に戻した範囲か、同じ世代で先に StoreRaw した添字だけ、が契約。世代つきのLoad / Storeと同じScratchで混ぜない — 世代のタグがワードに残り、素の読みがタグごと返す

## StoreRaw

```sober
@effects()
func StoreRaw(s mut Scratch, i int, v int)
```

s の i 番目を v にする（生のアクセサ — 世代に触れず、値の範囲の制限も無い。LoadRaw の対）

## LoadRaw16

```sober
@effects()
func LoadRaw16(s mut Scratch, i int) int
```

sを16ビットの項目の列と見たi番目（ワードi >> 2の (i & 3) × 16ビット目から — little endian・0〜65535）。生のアクセサ（LoadRawと同じ契約 — 世代に触れない・鮮度は呼び手が持つ）。i の範囲は 0〜4 × Cap − 1（外は列の添字と同じ panic）。64 ビットの LoadRaw / StoreRaw と同じ Scratch で混ぜてよい（読み書きするワードを分けて使う限り）

## StoreRaw16

```sober
@effects()
func StoreRaw16(s mut Scratch, i int, v int)
```

s の 16 ビットの i 番目に v の下位 16 ビットを書く（生のアクセサ — LoadRaw16 の対）

## LoadRaw32

```sober
@effects()
func LoadRaw32(s mut Scratch, i int) int
```

sを32ビットの項目の列と見たi番目（ワードi >> 1の (i & 1) × 32ビット目から — 0〜2^32 − 1）。iの範囲は0〜2 × Cap − 1

## StoreRaw32

```sober
@effects()
func StoreRaw32(s mut Scratch, i int, v int)
```

s の 32 ビットの i 番目に v の下位 32 ビットを書く（LoadRaw32 の対）

## RenewDense

```sober
@effects()
func RenewDense(s mut Scratch, n int)
```

s の先頭 n 項目を本当に 0 に書く（生のアクセサ版の Renew — O(n)。世代は進めない: 生のアクセサは世代を読まないので、この後LoadRawする範囲（\< n）を0にすれば「全部0に戻した」と同じ観測。leaseのウィンドウの約束（前のウィンドウの書きは見えない）も同じ理由で保たれる — ウィンドウの頭のLeaseAttachの世代は生のアクセサには効かないが、読む範囲を0にするのはこの関数）

## ScratchSized

```sober
type ScratchSized panic
```

NewScratch を容量のある Scratch に呼んだ（容量は 1 回だけ — 呼び手の契約違反）

## LeaseAttach

```sober
@effects(panic)
func LeaseAttach(s mut Scratch, blk []int, at int, i int)
```

task.Leaseの変換先（loaderが組む — 利用者の直の呼び出しはloaderが拒否）: ウィンドウのwのi番目のScratchのフィールドsを、ストレージblkのエリアatに付ける（at = −1 = 倒れ: 新しい割り当て）。blkの形はstd/taskのLocal（[指紋, n, 容量 × n, W, エリア …]・エリア = [フラグ, チェーン, (tag, ワード × 容量) …]）。付けるたびにエリアのtagを1世代進めて書き戻す（= Renew — 前のウィンドウの書きは見えない）。一周したらエリアのワードを本当に消す
