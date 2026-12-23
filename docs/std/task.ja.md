# std/task

日本語

`import "std/task"`

structured concurrency の表層（[language.md 11 節](../language.md)「表層」）と、多くの task から 1 つの状態への直列の更新 domain（NewDomain / Update / Read / Await — [language.md 11 節](../language.md)「domain」）。task.Run が scope を開き、その中で task.Spawn した子の task を Join / Try で待つ。taskの結果はコピーできるimmのデータ（string・slice・mapもJoin / Tryがscopeのregionへコピーする）。errorを返すtask（g が `(T, error?)` を返す）の Join は 2 値・Try は Outcome の Failed・Join も Try もしなかった失敗は scope の err へ集約

## Scope

```sober
type Scope struct {
    seal sealed
}
```

scope のハンドル（task.Run の本体の仮引数）

## Handle

```sober
type Handle[T] struct {
    seal sealed
}
```

子の task の handle（task.Spawn が返す）

## Cause

```sober
type Cause struct {
    seal sealed
}
```

子の死因（不透明 — 中身は実装が運ぶ実行時の値。コアでは抽象）

## ChildDied

```sober
type ChildDied error {
    cause Cause
}
```

scope の err: 本体は完走したが死んだ子がいた

## Outcome

```sober
type Outcome[T] union {
    Ok { v T }
    Failed { e error }
    Died { cause Cause }
}
```

task.Try の結果（死を値で見る — 監督の API）。Failed は error を返す task の失敗

## KB

```sober
const KB = 1024
```

予算の単位（バイト — `budget: 64 * MB`）

## MB

```sober
const MB = 1048576
```

予算の単位（バイト — `budget: 64 * MB`）

## GB

```sober
const GB = 1073741824
```

予算の単位（バイト — `budget: 64 * MB`）

## MS

```sober
const MS = 1000000
```

期限の単位（1 ミリ秒 — `deadline: 500 * MS`。値はナノ秒の相対時間 — 時刻源は CLOCK\_MONOTONIC）

## NotLowered

```sober
type NotLowered panic
```

呼び出し点の変換が外れた柵（到達しない）

## Run

```sober
@errors(ChildDied)
@effects(block)
func Run[T](f func(Scope) T, budget int?, wait bool?, deadline int?, backlog int?) (T, error?)
```

region を 1 段開き、本体 f をハンドルで走らせる。子が全部決着してから戻り、死んだ子がいれば err = ChildDied、無くて Join も Try もしなかった失敗があれば（生んだ順で最初のもの）err = その子の err。budget = この scope の天井（バイト・省略可 — 省略なら天井のノードを作らず、外の scope の天井だけが掛かる）。wait = true なら天井に入れない直接の子は縮退せずに入れるまで待つ（宣言 = 本当の上限 — [language.md 11 節](../language.md)「wait」。true / false の字面だけ・省略 = 外の scope の方針を継ぐ〔既定 = 縮退〕）。deadline = 開いた時点からの期限（相対・省略可）: 過ぎたら scope の中〔子孫の task も〕の I/O 呼び出しが io.Expired を返す — 走っている仕事は切らない（待ちの上限であって実行時間の上限ではない — [language.md 28 節](../language.md)「デッドライン」。入れ子は早い方）。backlog = この scope の中で生んだ子のうち、ワーカーの列に積んでおける未着手の本数（1〜255 に丸める・省略 = 外の scope から継ぐ〔既定 255〕）: 越えると生んだ task は譲って子をその場で先に走らせる（値は変わらない — 生む速さが掃く速さを上回る間の背圧。[language.md 11 節](../language.md)「未着手の子の上限」）。子の task も継ぐ

失敗のラベル: [`ChildDied`](#childdied)

## Spawn

```sober
@effects()
func Spawn[T](s Scope, g func() T, budget int?) Handle[T]
```

子のtaskを生む（gの捕獲はimmのデータだけ・結果はscopeのregionへコピーされる）。budget = この子を逐次で走らせたときの使用量の上界（バイト・省略可。書けば入場の見積もりの代わりに使う — 省略ならspawnの点ごとに観測した使用量の高水位〔観測の無い間は1 MiB〕が見積もり。呼び出しを含まない整数式）。budget の無い子の region 1 つの上限は 512 MiB（超えると RegionExceeded の死 — 大きい作業域の子は budget を書く・書けばそれ以上の 2 の冪）

## Join

```sober
@effects(block)
func Join[T](h Handle[T]) T
```

子の結果（死んでいたら呼び手も死ぬ — この子の死は私の死）

## Try

```sober
@effects(block)
func Try[T](h Handle[T]) Outcome[T]
```

子の結果を Outcome で（死は値）

## Sender

```sober
type Sender[T] struct {
    seal sealed
}
```

Sender / Receiver はチャネルの端点（送り端・受け端 — 単一の task が持つ。子へは Spawn の give: でだけ渡す — [language.md 11 節](../language.md)）

## Receiver

```sober
type Receiver[T] struct {
    seal sealed
}
```

チャネルの受け端（Sender の対 — NewChannel が組で返す。受けるのは Recv）

## NewChannel

```sober
@effects()
func NewChannel[T](cap int) (Sender[T], Receiver[T])
```

容量 cap（1 以上の整数の字面）の有界のチャネルの端点の組

## Send

```sober
@effects(block)
func Send[T](tx Sender[T], v T)
```

v を送る（満杯なら待つ）

## Recv

```sober
@effects(block)
func Recv[T](rx Receiver[T]) T?
```

次の値（空なら待つ。閉じて空なら nil — 何度受けても nil）

## RecvAll

```sober
@effects(block)
func RecvAll[T](rx Receiver[T], k func(T))
```

`for l <- task.Recv(rx) { … }` の変換先（loaderが呼び先を付け替える — 閉じて空になるまで受けてkへ渡す）

対の `SendAll` は実需まで足さない（[language.md 34 節](../language.md) の規則 2）。

## Close

```sober
@effects()
func Close[T](tx Sender[T])
```

送り端を閉じる（以後の Send は panic・二度目の Close も panic。受け手は残りを受け終えると nil を受ける）

## SpawnGive

```sober
@effects()
func SpawnGive[T, E](s Scope, give E, g func(E) T, budget int?) Handle[T]
```

`Spawn(s, give: ep, (ep) => …)` の変換先（loaderが呼び先を付け替える — 端点epをちょうど1つの子へ移す。親に残った別名は失効）

## Gather

```sober
@effects(block)
func Gather[T](hs []Handle[T]) []T
```

handle の列を生んだ順（正準順）で待って結果を集める fan-in（死んだ子があれば呼び手も死ぬ: Join と同じ）。handle の slice は関数の境界を越えないので、呼び出し点で展開される（loader の expands — 本体は普通の Sober）

## Map

```sober
@errors(ChildDied)
@effects(block)
func Map[T, U](xs []T, f func(T) U, budget int?) ([]U, error?)
```

xs の各要素に f を並列に（要素ごとに 1 task）適用し、結果を添字の順に返す（[language.md 11 節](../language.md): `([]U, error?)`。結果の型 U はラムダの結果から推論する。子が死ねば err = ChildDied で結果は空 — 死は Try で値にして集めず、scope の出口がerr に乗せる。死を見たら残りを Try しない — scope の値は ChildDied に決まり、後ろの純な子は切られる: Try すると走らせ直しになる）。f の捕獲は Spawn と同じ規則（実引数のラムダの本体が子の本体へ展開される）。呼び出し点で展開される（関数型の引数）

失敗のラベル: [`ChildDied`](#childdied)

## Pool

```sober
type Pool struct {
    seal sealed
}
```

名前つきプール（テナント・エンドポイント — [language.md 11 節](../language.md)「上限の木」）のハンドル: task.SpawnIn の第 2 実引数。1ワードはrtの台帳のノード（immのデータ — 子へ捕獲できる）。shedの単位 = プールのノード（枯れたノードの配下のSpawnInだけが失敗する）

## Shed

```sober
type Shed error
```

task.SpawnIn の失敗: プール（か祖先のプール）の天井に入れなかった — 受けられない、という値（io の入力 — 兄弟の予算の返却時刻に依る）

## PoolLimit

```sober
type PoolLimit panic
```

プールのノードの表が尽きた（NewPool を POOL\_MAX 回より多く呼んだ）

## Fixed

```sober
@effects(nondet)
func Fixed() int
```

taskの固定費（バイト）: 入場でtaskごとに宣言や見積もりへ足す量。チャンクの頭のページとスタックの1ページで、ランタイムの配置から決まる。プールの天井を「入れたいtaskの数 × 1本の宣言」で決めるときは、宣言にこの値を足して掛ける（net.Serveの conns: は、接続ごとに子1本の分も見て conns × (budget + Fixed()) × 2 にワーカーの作業の分を足す）

## MarkFailed

```sober
@effects()
func MarkFailed(p Pool)
```

プール p の失敗を 1 つ記帳する（Ledger の fail — 境界の API が「受けた仕事が error で終わった」を数える: net.Serve の handler の失敗）

## NewPool

```sober
@effects(panic)
func NewPool(budget int, parent Pool?) Pool
```

天井 budget バイトのプール（parent があればその下のノード — 入場は自分のノードから根のノードまで全部の天井を見る）

## PoolView

```sober
type PoolView struct {
    id int
    parent int
    cap int
    used int
    tasks int
    admit int
    shed int
    fail int
    died int
    timeout int
    evicted int
    conns int
    cut int
    borrowed int
    acceptRetry int
}
```

台帳のプールのノードの 1 行（id = 作った順の番号・parent = 親の id〔-1 = 無し〕・used / tasks = 計上中のバイト / task の数）

フィールド:

- `fail` — MarkFailed で記帳した失敗の数（net.Serve — handler が error を返した接続）
- `died` — このプールで入場した task の死の数（net.Serve — handler が死んだ接続）
- `timeout` — このプールで入場したtaskのうち、Serveの期限で待ちを切られた数（net.Serveでは、相手が送り終えない・受け終えない接続。taskごとに1回。handlerがio.Timeoutを返せばfailにも数えられる）
- `evicted` — このプールで入場したtaskのうち、入場を待つ接続があるときに枠を取り戻すために切られた数（net.Serve — 前の走査から受けていない・受けの遅い接続から順に。timeoutには数えない。handlerがio.Timeoutを返せばfailにも数えられる）
- `conns` — taskの数の天井（0 = 無し）。net.Serve の節は conns: を書いたときだけ持つ（入場はバイトの天井で決まる）。parent が -1 の行は Serve の全部の親で、天井は無い（0）
- `cut` — このプールで入場したtaskのうち、予約を越えて伸びようとしてプールか根の天井を越え、死んだ数（RegionExceeded{cause: budget}。diedの内数）
- `borrowed` — このプールとその下の節で入場したtaskが、今、予約を越えて借りている量の和（used・tasks と同じく下の節を含む。全部の行を足すと親の分が重なる）（バイト — usedの外。天井が数えるのは used + borrowed）
- `acceptRetry` — net.Serve の受け付けのループが accept の一時的な失敗（EMFILE・ENFILE・ENOBUFS・ENOMEM・ECONNABORTED）で受け直した回数の累計（接続を受けていないので shed には数えない）

## DomainView

```sober
type DomainView struct {
    waiting int
    maxWait int
    expired int
    poisoned int
}
```

domainの合計の行（Ledger().domains — [language.md 11 節](../language.md)「domain」の観測のインターフェース）: 全domainをまとめた1行

フィールド:

- `waiting` — 今 Await で待っている呼び出しの数
- `maxWait` — 待ったAwaitの到着から入るまでの最大（ns — 読むと0に戻るウィンドウの値・maxWaitと同じ流儀）
- `expired` — 本体を当てずに終わった待ちの回数の累計（待ちの上限の io.Timeout と、包む task.Run の期限の io.Expired）
- `poisoned` — 本体が死んで毒になった domain の数の累計

## LogView

```sober
type LogView struct {
    written int
    dropped int
    maxPending int
}
```

ログのsinkの観測（Ledger().logs — [language.md 42 節](../language.md)）: 全ワーカーの合計。written + dropped = print.Logを呼んだ数（書き出しを待っているレコードを除く）

フィールド:

- `written` — 書き出せたレコードの数の累計
- `dropped` — 書き切れずに捨てたレコードの数の累計
- `maxPending` — バッファに溜まった最大のバイト数（読むと0に戻るウィンドウの値・maxWaitと同じ流儀）

## LedgerView

```sober
type LedgerView struct {
    workers int
    cap int
    used int
    tasks int
    inline int
    over int
    declOver int
    borrowOver int
    borrowOverScope int
    shed int
    waits int
    maxWait int
    backlog int
    backlogYield int
    pin int
    pinGroups int
    parkShallow int
    parkDeep int
    parkDeepWin int
    parkSwap int
    pools []PoolView
    domains DomainView
    ceilWaiting int
    ceilWait int
    ceilWaitDied int
    logs LogView
    rcvHeld int
    sndHeld int
}
```

台帳の read-only のビュー（[language.md 11 節](../language.md)「メトリクス」）: 根 = プロセスの天井と計上中の量・縮退 / 天井を超えた入場 /宣言超過 / shed の数・ワーカー数、と名前つきプールのノード（作った順）

フィールド:

- `borrowOver` — 計上済みの上限が入場の量を越えて節から借りたとき、プールの節か根の天井を越えて死んだtaskの数の累計（RegionExceeded{cause: budget} — [language.md 11 節](../language.md)「予算と admission」）
- `borrowOverScope` — 同じく、scopeのbudget:の節の天井だけを越えたtaskの数の累計（記帳だけ — 死なない）
- `waits` — wait の scope で入場を待った回数（[language.md 11 節](../language.md)「wait」）
- `maxWait` — 走れるようになってから走るまでの待ちの最大（ns・全ワーカー。読むと0に戻る。実行待ちの列はFIFOなので、飽和した閉ループでは列の1周の時間の程度）
- `backlog` — 今の未着手の子の数（全ワーカーの列の和 — ワーカーあたり 255 まで。[language.md 11 節](../language.md)「未着手の子の上限」）
- `backlogYield` — 列があふれて子をその場で先に走らせた（生んだtaskが譲った）回数の累計（背圧が効いたフラグ）
- `pin` — ワーカーの CPU の固定の形（0 = なし・1 = L3 キャッシュを共有する CPU の群・2 = CPU 1 つ・3 = L3 の群が読めず CPU 1 つへ縮退したワーカーがある）
- `pinGroups` — 固定した群の数（ワーカーは起動の後に自分を固定する — 全部が数えられるのはワーカーが立ち上がった後）
- `parkShallow` — 接続のtaskがシャロースリープした回数の累計（本体より下のスタックを捨て、ワーカーのエリアを持たずにスリープした — [language.md 11 節](../language.md)「メトリクス」）
- `parkDeep` — 接続のtaskがワーカーのエリアを持ってディープスリープした回数の累計（エリアの交換 — 本体より下の枠が生きている待ち）
- `parkDeepWin` — シャロースリープできる点だったがエリアのウィンドウに中身があってディープスリープした回数の累計（parkDeepの内数 — 受けのregionに途中のリクエストを持って待つ等）
- `parkSwap` — シャロースリープする前に所有エリアとワーカーのエリアを入れ替えた回数の累計（parkShallowの内数 — ディープスリープの後の受け）
- `domains` — domain の合計の行
- `ceilWaiting` — プールの節か根の天井の空きを今待っているtaskの数（net.Serveの接続の本文の受け — [language.md 11 節](../language.md)「天井で待つ」）
- `ceilWait` — 天井の空きを待った回数の累計
- `ceilWaitDied` — 天井の空きを待つうちに期限が来た回数の累計（その後の確保が天井を越えれば、borrowOverとプールの節のcutにも数える）
- `logs` — ログのsink（print.Logを使わないプログラムは0）
- `rcvHeld` — 受信の上界（1本 RCV\_UB）で全体の上限に足している接続の今の本数: io\_uringの経路で、受信用のリングが尽きて読みの張りが外れた接続（次に張り直すか閉じるまで）。epollの経路の接続は、受け入れの予約にもともと受信の上界が入っているので数えない（language.md 11節「読みを張っていない接続の受信の数え」）
- `sndHeld` — 送信の上界（1本 SND\_UB = tcp\_wmem の上限 + 64 KiB）で全体の上限に足している接続の今の本数: 送りの累計が16 KiBを越え、送信バッファが空になる前の接続（io\_uringとepollの両方の経路）（language.md 11節「送り切っていない接続の送信の数え」）

## Ledger

```sober
@effects(nondet)
func Ledger() LedgerView
```

台帳の今の値（nondetのエフェクト — 読んだ値はスケジュールと時刻に依る）

## SpawnIn

```sober
@errors(Shed)
@effects()
func SpawnIn[T](s Scope, pool Pool, g func() T, budget int?) (Handle[T]?, error?)
```

プール pool の天井に入れれば子の task を生む（handle, nil）・入れなければ (nil, Shed{})（縮退しない — shed を望む境界の API ・[language.md 11 節](../language.md)「shed」）。入場はプールのノードから親のノードまで全部と根（根の天井を超えるときは give: と同じく超過で入場）。子と子の中の Spawn はプールの天井の下に計上される。g・budget は Spawn と同じ

失敗のラベル: [`Shed`](#shed)

## Local

```sober
type Local struct {
    blk []int
    seal localSeal
}
```

ワーカーローカルストレージのハンドル（region-domain-pool.md 4d節 — task.NewLocalが作る）: ワーカーごとにTを1つ持ち、task.Leaseのウィンドウに貸す。中身はNewLocalを呼んだregionに住むimmの列（regionの規則がそのまま効く — 外へ出すと列ごとコピーされる〔別のストレージ — 観測は同じ・遅いだけ〕）。子taskへはimmのデータとして捕獲で渡る。値を作れるのはNewLocalだけ（同一性の種類 — ゼロ値もリテラルも外では書けない）。型引数を持たない: ストレージのTはmutの列（pool.Scratch）を持つstructで、型引数に置けない（[language.md 25 節](../language.md) — 型引数はコピーできる型）。T の同一性は loader が型の名前から焼いた指紋で Lease ごとに照合する（違えば panic(LocalType{}) — 呼び手の契約違反）

フィールド:

- `seal` — 封（外では欄つきのリテラルを書けない — 指紋の語を合わせた偽の blk は、LeaseTake・LeaseAttach が blk の外を読み書きする）

## LocalType

```sober
type LocalType panic
```

NewLocalと違うTのウィンドウでLeaseした（ストレージのTの指紋が合わない）

## NewLocal

```sober
@effects(panic)
func NewLocal(prep func()) Local
```

T のストレージをワーカーの数だけ作る: `gzw := task.NewLocal((w mut flate.Work) => { pool.NewScratch(mut w.head, 1 << 15) … })`。ウィンドウのラムダはTのScratchのフィールドを定数の容量で整える文だけ（loaderの検査）。Tはスカラーとpool.Scratchのフィールドだけのstruct。呼び出し点はloaderが変換する（lease.sober — 本体は変換が外れたときの柵）

## Lease

```sober
@effects(panic)
func Lease[U](lp Local, body func() U) U
```

lpの今のワーカーのストレージをウィンドウbodyに貸す: `z := task.Lease(gzw, (w mut flate.Work) => flate.EncodeWith(mut w, b, 6))`。意味は「ウィンドウのたびに新しい値」— `{ mut w := T{}; 整え(mut w); body(mut w) }` と観測上同じ（スカラーは0・Scratchは全部0・容量はNewLocalの整えのまま）。ストレージが使用中（ウィンドウの中で譲ったtaskが持っている）なら新しい割り当てに倒れる（遅いだけ）。呼び出し点はloaderが変換する

## Domain

```sober
type Domain[S] struct {
    seal sealed
}
```

domain — 直列化された共有状態（[language.md 11 節](../language.md)「domain」）: 状態 S を 1 つ持ち、Update / Read / Await の本体を 1 つずつ当てる。捕獲でき、関数の実引数にできる。作った scope の値・task の結果にはできない（作った scope の出口で状態ごと消える）。チャネルは、作った scope か内側の scope で作った物にだけ送れる

## NewDomain

```sober
@effects()
func NewDomain[S](s Scope, init S, wait int?) Domain[S]
```

札 s の scope に状態の初期値 init を持つ domain を作る。wait = Await の待ちの上限（ナノ秒の相対時間・省略で既定値）。呼び出し点はdesugarがコアのdnewへ変換する（本体は変換が外れたときの柵）

## Update

```sober
@effects(nondet)
func Update[S, R](d Domain[S], f func(st mut S) R) R
```

fをdの状態に当て、fの値をコピーして返す。fは待たない・ioなし・nondetなし・明示のpanicなし・捕獲はimmのデータだけ

## Read

```sober
@effects(nondet)
func Read[S, R](d Domain[S], g func(st S) R) R
```

gの値をコピーして返す（状態は変えない）。gの約束はUpdateのfと同じ

## Await

```sober
@errors(io.Timeout, io.Expired)
@effects(nondet)
func Await[S, R](d Domain[S], f func(st mut S) R, when func(st S) bool, wait int?) (R, error?)
```

when が真になるまで待ってから f を当てる（待つ呼び出しは来た順に入る）。wait = 待ちの上限（省略なら NewDomain の wait）。R に、ゼロ値を持たない型（関数値・union）は含められない。when の約束は f と同じ。待ちが上限を越えたら io.Timeout（待ち直す余地がある）・囲む task.Run の期限が過ぎていたら io.Expired（期限の後の Await は待たずに io.Expired を返す — io.Timeout で待ち直す輪は、期限の後に io.Expired で抜ける）

失敗のラベル: `io.Timeout`・`io.Expired`
