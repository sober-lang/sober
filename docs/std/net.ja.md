# std/net

日本語

`import "std/net"`

TCP のリスナーと接続（[language.md 28 節](../language.md)の net）: 寿命は for の本体で言う（閉じる関数は無い）。`for l <- net.Listen(addr)? { … }`・`for c <- net.Dial(addr)? { … }`・`for c <- net.Accept(l)? { … }`（失敗しうる生成元 — [language.md 7 節](../language.md)）は本体を抜けたら std が閉じる（Listen / Dial は 1 回だけ渡す・Accept は受けるたびに渡す — break で止める）。本体の `?` は囲む関数の失敗（文形 for の規則 — 利用者のラムダは error? を返せないので k の形にはしない）。受信は `for chunk <- net.Recv(c)? { … }`（FIN = 列の終わり）・送信は `net.Send(c, b)?`（同期の写し）。socket の操作は std/internal/sys の型の付いた操作で書く。期限（task.Run の deadline:）は待ちも切る（待ちの途中で期限が来たら io.Expired）

## NoHost

```sober
type NoHost error
```

ホストの名前が引けない（NXDOMAIN・どの候補にも答えが無い・hosts にも無い）

## NonASCIIHost

```sober
type NonASCIIHost error
```

ホストの名前に非 ASCII の字がある（IDN は punycode〔xn--〕で渡す — 名前の解決の層は扱わない）

## Listener

```sober
type Listener struct {
    fd int
    seal netSeal
}
```

listenしているsocket（同一性の型 — コピーできない・外へ出せない・give: で渡せない。fdの番号は封）

## Conn

```sober
type Conn = internal.conn.Conn
```

接続（同一性の型 — Listener と同じ規則。Accept / Dial / Serve / Pair・tls.Serve の k の仮引数としてだけ生まれる）。secはTLSの接続の状態（tls.Serveが渡す接続だけが要素を1つ持つ — 平文の接続は空）。Recv / Send / Put / Flushはsecを見てTLSの読み書きへ分ける。実体はstdの内側（組めるのはstdだけ — 接続の値を偽造できない）

## MalformedAddr

```sober
type MalformedAddr error {
    addr string
}
```

addr の形の誤り。受ける形は "host:port"・"a.b.c.d:port"・"[IPv6]:port"・"[IPv6%zone]:port"（zone はインターフェースの名前か番号）と、Listen だけが受ける ":port" で、port は 0〜65535。角括弧の無い IPv6 の番地（"::1:80"）は誤り（どこまでがホストか決まらない）。Listen はホスト名を受けない（数字の番地か ":port"）

## AddrInUse

```sober
type AddrInUse error {
    addr string
}
```

Listen の addr のポートを、ほかのプロセスが使っている（bind か listen の EADDRINUSE）。同じユーザーの別の Sober のサーバーが使っているときは、この誤りにならず両方が受ける（Listen の SO\_REUSEPORT）

## MalformedHostName

```sober
type MalformedHostName error {
    name string
}
```

Dial の addr のホスト名が DNS の名前の綴りでない（長さが 0 か 253 字を越える・ラベルの長さや文字の規則）。name = 渡したホスト名

## Listen

```sober
@errors(MalformedAddr, AddrInUse, io.Expired, io.Denied, io.Other)
@effects(block, io, nondet)
func Listen(addr string, k func(Listener)) error?
```

addr で listen した Listener を 1 回だけ k に渡し（addr の "0.0.0.0:port" は IPv4 だけ・"[::]:port" は IPv6 だけ・ホストを省いた ":port" は両方。SO\_REUSEADDR・SO\_REUSEPORT・TCP\_NODELAY・backlog 65535 — somaxconn へ詰める・Go と同じ）、k が返ったら閉じる。SO\_REUSEPORT は Serve のワーカーごとの listener（同じ番地に足す）のため: 同じ uid の別のプロセスも同じ port に bind でき、接続をカーネルの振り分けで分け合う（同じ番地の 2 つ目の起動は AddrInUse にならずに黙って一部を受ける・別の uid は bind できない — 安全性ガイド〔docs/guide/security.ja.md〕の「Sober が守らないもの」）

失敗のラベル: [`MalformedAddr`](#malformedaddr)・[`AddrInUse`](#addrinuse)・`io.Expired`・`io.Denied`・`io.Other`

## ListenOn

```sober
@errors(MalformedAddr, AddrInUse, io.Expired, io.Denied, io.Other)
@effects(io, nondet)
func ListenOn(addr string) (int, error?)
```

Listen の開く所だけ（fd は呼び手が internal.conn.CloseFd で閉じる）。複数の待ち受けを全部開いてから受け始める http.server.Serve のため。std の外からは呼べない（loader が拒否する — 利用者は fd を持たない）

失敗のラベル: [`MalformedAddr`](#malformedaddr)・[`AddrInUse`](#addrinuse)・`io.Expired`・`io.Denied`・`io.Other`

## Port

```sober
@effects(io)
func Port(l Listener) int
```

l が bind している port（"…:0" で listen したときの割り当ての読み — getsockname）

## PortOn

```sober
@effects(io)
func PortOn(fd int) int
```

ListenOn の fd のポート。std の外からは呼べない（ListenOn と同じ）

## Accept

```sober
@errors(io.Closed, io.Timeout, io.Expired, io.Denied, io.Other)
@effects(block, io, nondet)
func Accept(l Listener, k func(Conn)) error?
```

l の接続を受けるたびに k に渡し、k が返ったら閉じる（列は終わらない — 本体の break か失敗で止まる。接続ごとの task・admission は Serve〔4a-3〕）

失敗のラベル: `io.Closed`・`io.Timeout`・`io.Expired`・`io.Denied`・`io.Other`

## Dial

```sober
@errors(MalformedAddr, MalformedHostName, NoHost, NonASCIIHost, io.Closed, io.Timeout, io.Expired, io.Denied, io.Other)
@effects(block, io, nondet)
func Dial(addr string, k func(Conn)) error?
```

addr（"a.b.c.d:port"・"[IPv6]:port"・"ホスト名:port"）へ接続した Conn を 1 回だけ k に渡し、k が返ったら閉じる。ホスト名は /etc/hosts と/etc/resolv.conf の nameserver で引いた番地へ順に繋ぐ（最初に繋がった 1 つ。名前の解決は dns.sober）

失敗のラベル: [`MalformedAddr`](#malformedaddr)・[`MalformedHostName`](#malformedhostname)・[`NoHost`](#nohost)・[`NonASCIIHost`](#nonasciihost)・`io.Closed`・`io.Timeout`・`io.Expired`・`io.Denied`・`io.Other`

## Recv

```sober
@errors(io.Closed, io.Timeout, io.Expired, io.Denied, io.Other)
@effects(block, io, nondet)
func Recv(c Conn, k func([]byte)) error?
```

c の受信を切片ずつ k へ渡す（失敗しうる生成元 — `for chunk <- net.Recv(c)? { … }`）。相手が閉じたら（FIN）列が終わる。切片はこの反復の region の []byte（1 回の read の分・最大 64 KiB）。TLSの接続（tls.Serveが渡すc）では、切片は受けたrecordを開いた平文（1回のreadに揃ったrecordの分 — recordの途中は接続の状態に持ち越す）で、相手のclose\_notifyで列が終わる。kがPutで積んだ分は、切片1つをkへ渡し終えるたびに送る。相手のfatal alertはio.Closed、壊れたrecord（こちらがalertを送って閉じる）はio.Other{errno: 71}（EPROTO）。breakで抜けた後も、次のRecvが続きを読む

失敗のラベル: `io.Closed`・`io.Timeout`・`io.Expired`・`io.Denied`・`io.Other`

## Send

```sober
@errors(io.Closed, io.Timeout, io.Expired, io.Denied, io.Other)
@effects(block, io, nondet)
func Send(c Conn, b []byte) error?
```

b を全部 c へ送る（同期 — 短い書きは続きから・MSG\_NOSIGNAL で相手が閉じた後の書きは io.Closed）。TLSの接続ではapplicationのrecordにして送る（Put + Flush。空のbは送らない）

失敗のラベル: `io.Closed`・`io.Timeout`・`io.Expired`・`io.Denied`・`io.Other`

## Put

```sober
@errors(io.Closed, io.Timeout, io.Expired, io.Denied, io.Other)
@effects(block, io, nondet)
func Put(c Conn, b []byte) error?
```

bをcの送信バッファに積む（送りの2段階の1段目）。Flushか、Recvのkが戻ったときか、送信バッファに入らない次のPutが送る。TLSの接続ではapplicationのrecordにして積む（入らなければ積んだ分を送ってからその場で送る — 順序は保つ）。平文の接続ではSendと同じ

失敗のラベル: `io.Closed`・`io.Timeout`・`io.Expired`・`io.Denied`・`io.Other`

## Flush

```sober
@errors(io.Closed)
@effects(block, io, nondet)
func Flush(c Conn) error?
```

cの送信バッファに積んだ分を送る（無ければ何もしない。平文の接続は積まないので何もしない）

失敗のラベル: `io.Closed`

## Serve

```sober
@errors(io.Closed, io.Timeout, io.Expired, io.Denied, io.Other)
@effects(block, io, panic, nondet)
func Serve(l Listener, h func(Conn) error?, budget int?, conns int?, reject string?, region int?, backlog int?, stop (func())?, drain int?) error?
```

lの接続を受けるたびに接続1本 = task 1本でhを走らせる（acceptのループはstdが持つ — ワーカーごとに1本・lと同じ番地にSO\_REUSEPORTで足したlistenerで受ける）。hは `func(c net.Conn) error?`（名前つき関数をそのまま — `net.Serve(l, echo, …)`。η 展開 — [language.md 25 節](../language.md)）。h の失敗は Serve が吸収する（接続を閉じて続ける — 数えるのは Serve のプールの Ledger の fail・死は died）。admission は名前つきプールのノード 1 つ（天井 = バイト + ワーカー数 × ワーカーごとの作業の分 — 作業の分 = ワーカーで走っているtaskが予約を越えて借りる分。足した分は入場に使わない）+ 接続ごとの SpawnIn（budget = 接続 1 本の上界・省略時は 64 \* task.KB）。天井のバイトは、conns があれば conns × 2 × (budget + task.Fixed())（task.Fixed() = taskの固定費。本数の天井も conns。2倍のうち1つ分は接続ごとの進行の保証 — 天井は、全部の接続が自分の子〔HTTP/2のストリームなど〕を1本ずつ、接続の予約と同じ大きさで同時に走らせる量を持つ。接続で埋まった天井でも子が入場できる。余白は接続ごとに取り分けず、天井の中で分け合う）、無ければ根の天井の残りからlistener の待ち行列とランタイムの列の分を引いた量（本数の天井なし — 入場はバイトの天井で決まる）。入れなければ reject の定数のバイト列を 1 回送って閉じる（利用者のコードは走らせない）。reject を省けば、受けた接続を listener ごとのランタイムの列で待たせ、空きができたら列のいちばん新しい接続から入れる。列が上限に達したら1本を閉じる（shed に数える。まだ1バイトも受けていない接続の古い順、無ければ頭の近くで未読のバイト数がいちばん多い接続）。入場を待つ接続があるときは、受けの無い・遅い入場済みの接続から切って枠を取り戻す（Ledger の evicted）。プロセス全体のメモリ上限に入らない接続は、reject の有無に依らず待たせずに断る（reject があれば送って閉じる・shed に数える）。io\_uring の経路でない構成（epoll の経路）も同じ形。listener の backlog は根の天井の残りから導いた値に置き直す。task.Ledger() の pools には、このプロセスの Serve の全部（tls.Serve も）の親の節が1行ある（parent が -1・conns = 0）。h の死は Serve の scope が吸収してServe が閉じる（接続の task の登録簿 — 死んでも出口で閉じる）。Serve が返るのは listener の失敗か、Serve を包む scope の期限（accept の待ちが切れる）か、stop が返ったとき — 走っている接続の決着を待ってから。accept の一時的な失敗（fd の上限 EMFILE・ENFILE・カーネルのメモリ ENOBUFS・ENOMEM — 5 ms から2倍ずつ・上限 1 秒待ってから・相手が去った ECONNABORTED — 待たずに）では返らずに受け直す（Ledger の Serve の行の acceptRetry に数える。資源が尽きた形は、続いた失敗の始まりに stderr へ1行 — 10 秒に1行まで）。listenerの失敗は1つでも全部のループを止める（残りのlistenerをshutdown — 受けていないlistenerに接続が振られて残らないように）: 以後lはlistenしていない。Serve が足した listener は Serve が閉じる・l は Listen が閉じる。始まりで、このプロセスの全部の Serve（tls.Serve も）の受け付けのループの計上の和（listener 1本につきワーカーごとに1本 × (16 KiB + task.Fixed())）がプロセス全体のメモリ上限の1/8を越えたら、原因と必要な最小のメモリ制限（listener が1つ増えるごとの増分も）を stderr に1行出して、終了コード102で終える。region = 接続の task の region 1 つの上限（既定 128 \* task.MB・2 の冪に切り上げ・1 MiB〜512 MiB〔子の task の既定〕の外は panic(arg.OutOfRange)）: 超えるとその接続の task の死（RegionExceeded{cause: slot\_capacity} — Serve が吸収し Ledger の died が数える）。小さいスロットは既定のスロットを割って深度ごとに 1 本（接続数 × 深度ぶんの VA を減らす — [language.md 11 節](../language.md)「接続の task の小さいスロット」）。stop = 返ったら止め始める関数（Serve が立てた task の中で1回呼ぶ。`stop: os.Terminated` はシグナルで・domain を待つラムダは自分の条件で止める）。止め方: listener を閉じて新しい接続を断り、http.server.ServeConn の接続は、要求を待っているだけなら閉じ、処理中なら最後まで答えてから閉じる（ほかのハンドラの接続は待つ）。drain（task.MS の倍数・既定 8 秒・0 は待たない・負は panic(arg.OutOfRange)）が過ぎたら、残りの接続の io の待ちを切る（走っている計算は止めない）。それから nil を返す。SIGTERM・SIGINT が届いたときは、stop の有無に依らず、os.Terminated で待つ task がいなければ、プロセスの全部の Serve（tls.Serve も）が同じ段階を踏み、済むか drain が過ぎたらプロセスが終わる（Serve は返らない。終わり方はシグナルの既定の動作と同じ）。2回目のシグナルではすぐ終わる。backlog = 接続の task とその子が列に積んでおける未着手の子の本数（1〜255・外は panic(arg.OutOfRange)・既定 255 — task.Run の backlog: と同じ。観測は task.Ledger() の backlog / backlogYield）

失敗のラベル: `io.Closed`・`io.Timeout`・`io.Expired`・`io.Denied`・`io.Other`

## WaitView

```sober
type WaitView struct {
    waiting int
    limit int
}
```

受け付けを待っている接続の数（読んだ時点の値）と、その上限

フィールド:

- `waiting` — このプロセスの net.Serve・tls.Serve の全 listener の、受け付けの待ち行列の長さと、受けて入場していないランタイムの列の本数と、入場を待って受け付けのループが手に持っている接続の数の和
- `limit` — 全 listener の待ち行列の大きさの和（waiting がこれに張り付いていれば、新しい接続はカーネルが落として相手の SYN の再送で待つ）

## Waiting

```sober
@effects(nondet)
func Waiting() WaitView
```

このプロセスの Serve が受け付けを待たせている接続の数（task.Ledger と同じく読んだ時点の値 — 入場が埋まると増える。スケールアウトの判断に読む）。listener ごとに TCP\_INFO（listener では tcpi\_unacked = 待ち行列の長さ・tcpi\_sacked = 大きさ）を 1 回読む。断った接続は task.Ledger() の shed

## Pair

```sober
@errors(io.Closed, io.Timeout, io.Expired, io.Denied, io.Other)
@effects(block, io, nondet)
func Pair(server func(c Conn) error?, client func(c Conn)) error?
```

繋がった接続の組（一方へ送ったバイトが他方の受けに届く — カーネルのsocketpair・AF\_UNIXのstream・非ブロック）の一方をserverへ子のtaskで、他方をclientへ呼び手のtaskで渡す。clientが返ったらclientの側を閉じ（serverの受けは相手の閉じで終わる）、serverの終わりを待って戻る。serverの誤りの値は吸収する（結果はclientが受けたバイトで見る）。serverの死（panic）は呼び手に伝わる（子のJoinと同じ — 例と試験で見落とさない）。Pairが返す誤りはsocketpairの失敗だけ。例と試験で、ポートを使わずにサーバーとクライアントを1つのプログラムの中で繋ぐのに使う（ServeConnの受けの待ち・期限・送信バッファリングは本物の接続と同じ道で走る）。serverは並行に走るので、可変を捕獲できない（net.Serveのhandlerと同じ規則）

失敗のラベル: `io.Closed`・`io.Timeout`・`io.Expired`・`io.Denied`・`io.Other`
