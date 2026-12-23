# std/http/server

日本語

`import "std/http/server"`

HTTPのサーバ（既定はHTTP/1.1・`proto:` でHTTP/2も受ける〔平文のh2c・TLSではALPNでh2に決まった接続〕）: 接続1本のリクエストを順に表のハンドラへ渡し、レスポンスを書く。接続1本 = task 1本はnet.Serveの仕事で、ServeConnは包まない（利用者が `(c) => http.server.ServeConn(c, t)` を net.Serve に渡す）。ポートを開く所から止める所までを任せるなら、Serveを使う。リクエスト1件 = 表のハンドラの呼び出し1回 = 反復1回のregion（DOMの「1フレーム1 region」と同じ基準）。チャンク1つに入ったリクエスト（パイプライン）のレスポンスはまとめてsend 1回（積んだ列が64 KiBを超えたら、そこで送ってから続きを処理する）。ヘッダはヘッダ部のバイト列の上の位置の線形の表（mapにしない）。ルーターはルートの表（`[]Route`。データ）と純関数の合成（Mount / Merge）+ dispatch（ServeConn が表を引いてハンドラを呼ぶ）。ミドルウェアは before / after の組。範囲: HTTP/1.1と1.0のリクエスト・keep-alive（1.1の既定。1.0はConnection: keep-alive）・Connection: close・パイプライン・本文はContent-Lengthとchunked（chunkの拡張は文法を確かめて読み捨てる。trailerは読み捨てる）・レスポンスのgzip（ServeConnのcompression:）・レスポンスのstream（Responseのstream。長さ既知はContent-Length、長さ不定はchunked〔HTTP/1.0は閉じで区切る〕）・SSEのイベントの組み立て（FormatEvent）。誤りのレスポンスの後は閉じる。誤りのstatusはRFC 9110・9112に合わせる: 400 = 形の誤り（Hostが無いHTTP/1.1のリクエスト・2本以上のHost・形の誤ったHostの値・ヘッダの値の制御文字・chunkの拡張の文法の誤り・chunkedが最後に1回でないTransfer-Encoding・HTTP/1.0のTransfer-Encoding・版の文字列の文法の誤りを含む。Transfer-Encodingの空の要素は読み飛ばす）・414 = リクエスト行のターゲットの途中でヘッダ部の上限・431 = それ以外のヘッダ部の上限・413 = 本文の上限・501 = chunkedが最後に1回あり、ほかの符号化を含むTransfer-Encoding（chunkedのパラメータは読み捨てる）・505 = 形は正しく1.0と1.1以外の版。TLSは、Serveに渡すListenの tls: か tls.Serve で受ける。入れないもの: 動的なbrの圧縮（前もって圧縮したbrのファイルは、Staticの precompressed: で送れる）・レスポンスのtrailer・URLのデコード・Serverヘッダ。Expect: 100-continueは、ヘッダ部が揃い本文が未着のときに100を送る（本文が上限を越えるならヘッダ部の時点で413）。リクエストのヘッダ部はUTF-8で検査する（0x80以上のobs-textは400）チャンクをまたぐリクエスト: 残りを接続ごとの持ち越しの列へコピーし、次のチャンクと繋いだコピーを反復のregionに作って読み直す。ヘッダ部が揃って本文を待つリクエストは、本文が揃うまで読み直さない: Content-Lengthの本文は持ち越しの列へ足し、chunkedの本文は届いた分から解いて、解いた本文だけを持ち越しの列へ積む（生のバイトは途中で切れた1行だけ）。持ち越しの列は、ヘッダ部の上限 + 本文の上限 + 18バイトまで伸びる

## Proto

```sober
type Proto int
```

ServeConnが応じるプロトコル（proto:）

## H1

```sober
const H1 = 1
```

HTTP/1.1だけ（既定）

## H2

```sober
const H2 = 2
```

HTTP/2（h2c — 事前知識）だけ: 最初のバイトが接続の前置きでなければ、GOAWAY（PROTOCOL\_ERROR）を送って閉じる

## Both

```sober
const Both = 3
```

両方: 最初の24バイトが接続の前置きならHTTP/2、でなければHTTP/1.1。先頭の行が `PRI * HTTP/2.0` なのに残りが前置きと違えば、HTTP/2の試みと見てGOAWAY（PROTOCOL\_ERROR）で閉じる（RFC 9113 3.4）。それ以外の前置きでないバイトはHTTP/1.1の要求として読む

## StaticView

```sober
type StaticView struct {
    cap int
    used int
    miss int
}
```

Staticのファイルのキャッシュ（rootごとの領域の合計）

フィールド:

- `cap` — 登録したrootのmemory: の和（バイト — 根の台帳に固定の項として足した量）
- `used` — キャッシュが持っているバイト（全部のrootの記録の和）
- `miss` — キャッシュから返せずにファイルを開いた回数の累計（無い〔404〕は数えない）

## StreamView

```sober
type StreamView struct {
    used int
    peak int
}
```

HTTP/2のストリームの応答を置くバッファ（プロセスで1つ）

フィールド:

- `used` — 使っているバイト
- `peak` — その最大

## LedgerView

```sober
type LedgerView struct {
    static StaticView
    streams StreamView
}
```

Ledger()の結果（機能ごとの組）

## Ledger

```sober
@effects(nondet)
func Ledger() LedgerView
```

読んだ値はスケジュールと時刻に依る

## NotMultipart

```sober
type NotMultipart error
```

リクエストに Content-Type が無いか、multipart/form-data でない。レスポンスはふつう 415

## TooManyParts

```sober
type TooManyParts error {
    limit int
}
```

部分の数が上限（limit = 1000）を越える。レスポンスはふつう 413

## PartHeaderTooLarge

```sober
type PartHeaderTooLarge error {
    limit int
}
```

部分のヘッダの大きさが上限（limit = 8192 バイト）を越える。レスポンスはふつう 413

## MalformedMultipart

```sober
type MalformedMultipart error
```

multipart/form-data の本文の形の誤り（boundary が無いか形が違う・境界の行や部分のヘッダの形の誤り・name / filename / Content-Type が UTF-8 でない・閉じの境界が無い）。レスポンスはふつう 400

## Part

```sober
type Part struct {
    name string
    filename string?
    contentType string
    body []byte
}
```

multipart/form-data の部分 1 つ（Multipart の結果 — 本文の順）

フィールド:

- `name` — Content-Dispositionのname（フォームのフィールドの名前）
- `filename` — Content-Dispositionのfilename（ファイルのフィールド — 中身はブラウザが送った名前のまま。パスとして使うなら検査は呼び手。ファイルを選ばなかったフィールドはブラウザが "" を送る）。filenameの無い部分（テキストのフィールド）はnil
- `contentType` — 部分の Content-Type（前後の空白を除いた値・無ければ "" — RFC 7578 4.4 の既定は text/plain）
- `body` — 部分の本文（r.body の切り出し — 区切りの前の CRLF は含まない）

## Multipart

```sober
@errors(NotMultipart, TooManyParts, PartHeaderTooLarge, MalformedMultipart)
@effects()
func Multipart(r Request) ([]Part, error?)
```

r の本文（Content-Type が multipart/form-data — boundary つき）の部分の列（本文の順）。前置き（最初の境界の前）と後置き（閉じの境界の後）は読み飛ばす。境界の行の後の空白（transport-padding）は許し、行の終わりは CRLF だけ（LF だけは誤り）。部分のヘッダは `名前: 値` の行の並び（折り返しは誤り）で、Content-Disposition（form-data・name 必須）はちょうど 1 本・Content-Type は 0 か 1 本・他の行は読み飛ばす。引数の値は token か quoted-string（'\' は後ろが区切りの字〔'"' '\' など〕のときだけ外す — Windows のパスをそのまま送る古いブラウザの形を壊さない）・引数の名前は大小を無視・同じ引数が 2 つは誤り。name / filename は UTF-8 であること。部分の本文は次の「CRLF + "--" + boundary」の手前まで — その後ろが "--"（閉じ）か空白 + CRLF でなければ誤り（boundary が本文に出ている）。閉じの境界が無い・部分が 1000 を超える・部分のヘッダが 8 KiB を超える = 誤り。部分 0 個（閉じの境界だけ）は空の列:

```sober
func upload(r http.server.Request) http.server.Response {
    parts := http.server.Multipart(r) catch return http.server.Status(http.BadRequest)
    for i <- iter.Range(0, len(parts)) {
        p := parts[i]
        f := p.filename
        if p.name == "file" && f != nil { save(f, p.body) }
    }
    return http.server.Text("ok")
}
```

失敗のラベル: [`NotMultipart`](#notmultipart)・[`TooManyParts`](#toomanyparts)・[`PartHeaderTooLarge`](#partheadertoolarge)・[`MalformedMultipart`](#malformedmultipart)

## Listen

```sober
type Listen struct {
    addr string
    tls tls.Config?
    proto Proto?
    maxHead int?
    maxBody int?
    headWait int?
    bodyWait int?
    sendWait int?
    compression Gzip?
    work task.Local?
    conns int?
    budget int?
    region int?
    reject string?
    backlog int?
}
```

待ち受け1つと、そこで受けた接続の設定。欄の意味と既定は、同じ名前の net.Serve・tls.Serve・ServeConn の引数と同じ（省けば既定）。addr は net.Listen の番地。tls があれば TLS で受け、ALPN は proto から決める（H1 は http/1.1・H2 は h2・Both は両方。Config の ALPN は使わない）

## Bound

```sober
type Bound struct {
    listen Listen
    port int
}
```

開いた待ち受け。port = 実際のポート（addr のポートが 0 なら、カーネルが割り当てた番号）

## ListenDenied

```sober
type ListenDenied error {
    addr string
}
```

addr を開く権限が無い

## ListenFailed

```sober
type ListenFailed error {
    addr string
    errno int
}
```

addr を開けない（ポートが使用中の net.AddrInUse と、ListenDenied のほか）。errno = カーネルの誤りの番号

## AcceptFailed

```sober
type AcceptFailed error {
    addr string
    errno int
}
```

addr は開いたが、接続を受けている途中で、受け付けが続けられなくなった。errno = カーネルの誤りの番号

## Serve

```sober
@errors(net.MalformedAddr, net.AddrInUse, ListenDenied, ListenFailed, AcceptFailed, io.Expired)
@effects(block, io, panic, nondet, Stream, Handler, Before, After)
func Serve(listen []Listen, t Table, stop (func())?, drain int?, ready (func(open []Bound))?) error?
```

listen の全部を開いてから、表 t で要求に答える。どれか1つでも開けなければ、1つも受けずに誤りを返す。ready は、全部を開いた後・受け始める前に1回だけ呼ぶ（listen と同じ順）。返るのは、受け付けの1つが失敗したとき・stop が返ったとき・包む scope の期限のとき（io.Expired）で、どの場合も残りの待ち受けを止めてから返る。止め方（stop・drain・SIGTERM・SIGINT の扱い）は net.Serve と同じ。範囲の外の region・backlog・drain は、net.Serve と同じく panic(arg.OutOfRange) で、1つも開かずに終わる。同じユーザーの別の Sober のサーバーが使っているポートは、net.AddrInUse にならずに両方が受ける（net.Listen の SO\_REUSEPORT）

失敗のラベル: `net.MalformedAddr`・`net.AddrInUse`・[`ListenDenied`](#listendenied)・[`ListenFailed`](#listenfailed)・[`AcceptFailed`](#acceptfailed)・`io.Expired`

## Request

```sober
type Request struct {
    method string
    path string
    query string
    head utf8.View @credential
    headers []int
    body []byte
    pattern string
}
```

リクエスト1件（この反復のregion — ハンドラが返ったら消える。外へ持ち出すならコピーする）

フィールド:

- `path` — リクエストの対象の '?' の前（生のまま — %のデコードはしない）
- `query` — リクエストの対象の '?' の後（生のまま — %のデコードはしない）
- `head` — リクエストのヘッダ部（リクエスト行からヘッダの終わりの空行まで — 検査済み）。認証のヘッダを含むので認証の源（stdの外のpackageで読むと、その値と読んだ関数は認証に届く — [language.md 12 節](../language.md)「出所の依存」。stdの中の読み〔Header・dispatchのコピー〕は源にしない）
- `headers` — headの上のヘッダの位置 × 本数。1本 = 2ワード [名前の始め | 終わり \<\< 32, 値の始め | 終わり \<\< 32]（lo32 / hi32で読む — ヘッダ部は4 GiB未満）
- `body` — 本文（Content-Lengthの分・chunkedは繋いだコピー）
- `pattern` — dispatchが一致させたルートのpath（"/users/:id" — ルーターを通らないリクエストは ""。Paramはこれとpathを並べて歩く）

## Response

```sober
type Response struct {
    status http.StatusCode
    contentType string
    body []byte
    length int?
    stream Stream?
    headers Headers?
    coded Coded?
    cache Cache?
    validators Validators?
    cookies []SetCookie
    delay int
}
```

レスポンス（status・Content-Type〔"" なら書かない〕・本文）。streamがあれば本文の代わりにServeConnがstreamを呼び、streamがemitに渡したバイト列をそのまま送る（コールバック形式〔継続渡し / CPS〕— [language.md 28 節](../language.md)w2の「レスポンスの枠」）。レスポンスヘッダは、streamが最初に待つか走り終えた時までに送る（待たずに長く計算するstreamでは、ヘッダの到着が遅れる。SSE・Sleep・I/Oで待つstreamは、最初の待ちでヘッダが出る）。emit 1回 = 送り1回（emitをまたいでバッファしない）。length があれば Content-Length（stream が emit で送る合計は length ちょうどであること — ServeConn は合計を数え、超えた emit は送らず・stream が返った時点で合計が length でなければ閉じる〔相手は本文の切れで知る〕）。length が nil（長さ不定）なら Transfer-Encoding: chunked（emit 1 回 = chunk 1 つ・空の emit は送らない・stream が nil で返ったら終端のchunk）— HTTP/1.0のリクエストにはContent-Lengthもchunkedも書かず、streamが返ったら閉じる（閉じで区切る）。streamが誤りを返したら終端を書かずに閉じる。compression: があり・Content-Typeが圧縮向き・リクエストがgzipを受け・codedが無いstreamのレスポンス（長さ既知ならlengthが1024以上のとき）はgzipにしてchunkedで送る（emit 1回 = deflateの sync flush 1回 = chunk 1つ・ウィンドウはemitをまたいで持ち越す・HTTP/1.0は閉じで区切る・Varyはbodyのレスポンスと同じ）。HEADでは呼ばない（レスポンスヘッダはGETと同じ）。streamはリクエストの値（pathなど）を捕捉してよいクロージャ。Fileは捕捉させずpathを捕捉してstreamの中で開く。送りの状態out（Out — 中身はstd/http/serverの外から見えない）は呼び手が持ち、emitを呼ぶたびに `emit(mut out, b)` と渡す（クロージャはmutを捕捉しない — [language.md 25 節](../language.md)「関数型のmut仮引数」）:

```sober
func handle(r http.server.Request) http.server.Response {
    return http.server.Response{status: 200, contentType: "text/plain", length: n, stream: (out, emit) => sendFile(r.path, mut out, emit)}
}
func sendFile(path string, out mut http.server.Out, emit func(out mut http.server.Out, b []byte) error?) error? {
    f := io.Open(path)?
    defer io.Close(f)
    for b <- io.Chunks(f)? { emit(mut out, io.Raw(b))? }
    return nil
}
```

フィールド:

- `length` — streamの本文の長さ（Content-Length — nil = 長さ不定 = chunked）。bodyのレスポンスでは読まない。304では、compression: のVaryを200と同じ条件で決めるための200の本文の長さ（contentTypeと組で。304はContent-Typeを書かない）
- `headers` — 任意ヘッダ（書いた順に Cache-Control の後へ）。std/http/server が書く名前（Date・Content-Type・Content-Length・Content-Encoding・Transfer-Encoding・Connection・Vary）・保存の方針と検証子の名前（Cache-Control・CDN-Cache-Control・Surrogate-Control・ETag・Last-Modified — 書くのは型のフィールドcache / validatorsだけ）・tokenでない名前・field-valueでない値（制御文字・前後の空白）・1行だけの欄（Locationなど。singleFieldの表）の2本目はpanic(BadHeader)。表に無い欄（リストの欄・アプリが定めた欄）は同じ名前で何本でも書ける。レスポンスの分割の封:     http.server.Response{status: 200, contentType: "text/plain", body: b, headers: http.server.Headers{list: []http.Field{http.Field{name: "X-Request-Id", value: id}}}}
- `coded` — 本文の符号化を選んだレスポンス（Staticのprecompressed — 下のCoded）。あればServeConnはVary: Accept-Encodingを書き、encodingが空でなければContent-Encoding を書き、compression: を掛けない
- `cache` — 保存の方針（Cache-Control）。レスポンス1件で書くのはPrivate / NoStore — 共有キャッシュも保存してよい方針（Fresh）はルートの行（Route.cache・Staticのcache:）で書き、dispatchがこのフィールドの無いレスポンスにコピーする〔stdの外でレスポンス1件にFresh / Sharedを書くとanalyzerが拒否する〕）。どこにも無ければ `Cache-Control: private`（利用者のブラウザだけが保存してよい — 認証つきのリクエストのレスポンスをCDNの規則が拾う形〔web cache deception〕の入口を狭める既定）    http.server.Response{status: 200, contentType: "text/plain", body: b, cache: http.server.NoStore{}}
- `validators` — 検証子（ETag・Last-Modified — 作れるのはstd/http/serverだけ: 封の型。同じ検証子を別の利用者の中身に付けると、検証しに来たキャッシュへの304で他人の版が出る — 検証子は中身から std が作る）
- `cookies` — Set-Cookie（書けるのはこのフィールドだけ — 下のSetCookie）。書いた順に任意ヘッダの後へ
- `delay` — 送る前の待ち（ミリ秒 — Delayed で付ける。0 以下 = 待たない）。接続の task はハンドラから戻った浅い点で待つ

## Validators

```sober
type Validators struct {
    etag string
    modified int
    seal validSeal
}
```

レスポンスの検証子（ETagとLast-Modified — Staticが作る。modifiedは秒・0以下はLast-Modifiedを書かない）

## Coded

```sober
type Coded struct {
    encoding string
}
```

レスポンスの本文がリクエストのAccept-Encodingで選ばれたこと（encoding = 選んだ符号化〔"br" / "gzip"〕・"" = 候補を見たが元のまま）。本文は既にその符号化のバイト列（ServeConnは圧縮しない — 選ぶだけ）。同じURLのレスポンスがリクエストのヘッダで変わるので、元のままのレスポンスにもVaryを付ける

## Headers

```sober
type Headers struct {
    list []http.Field
}
```

任意ヘッダの列（Responseのフィールドをoptionの包みにしてあるのは、フィールドを持たないレスポンス〔大半〕のパスに空の列の確保とregionの付け替えを積まないため）

## SetCookie

```sober
type SetCookie struct {
    name string
    value string
    maxAge int?
    path string?
    domain string?
    sameSite SameSite?
    dangerouslyAllowHttp bool
    dangerouslyScriptReadable bool
} @personal
```

Set-Cookieの1本（Response.cookiesの要素。Set-Cookieを書けるのはこのフィールドだけ。生のSet-Cookieをheadersに書くとpanic(BadHeader)）。利用者ごとの値（`@personal`）: 共有キャッシュに保存されうる方針（`@stored`・`@shared`）のルートとレスポンスでは返せない（analyzerが拒否・実行時はpanic(BadHeader)）。省いたフィールドのゼロ値が安全な側: Secure・HttpOnly・SameSite=Lax・Path=/・Domainなし（host-only — サブドメインへ送らない）・Max-Ageなし（ブラウザを閉じるまで）。緩めるフィールドはdangerouslyの綴り（grepで全部拾える）。値は符号化しない — cookie-octet〔英数字と記号のうち空白・`"` `,` `;` `\` 以外〕に収まらない値は呼び手がurl.Escapeかbase64urlで包む。名前・値・フィールドの組み合わせが書けなければpanic(BadHeader{name: "Set-Cookie"})

```sober
http.server.Response{status: 200, contentType: "text/plain", body: b, cookies: []http.server.SetCookie{http.server.SetCookie{name: "__Host-sid", value: tok}}}
```

フィールド:

- `maxAge` — 秒（0 = 今ある cookie を消す・負は書けない）。nil = Max-Age を書かない
- `path` — nil = "/"
- `domain` — nil = Domain を書かない（host-only）
- `sameSite` — nil = Lax
- `dangerouslyAllowHttp` — trueでSecureを外す（httpの開発環境だけのオプション — SameSiteNone・名前の \_\_Host- / \_\_Secure- とは組めない）
- `dangerouslyScriptReadable` — true で HttpOnly を外す（スクリプトから読ませる）

## SameSite

```sober
type SameSite union {
    SameSiteLax {}
    SameSiteStrict {}
    SameSiteNone {}
}
```

SameSite 属性（RFC 6265bis 5.4.7 — None は Secure が要る）

## Stream

```sober
type Stream func(out mut Out, emit func(out mut Out, b []byte) error?) error? @errors(emit, io.NotFound, io.Denied, io.Timeout, io.Expired, io.Other)
```

レスポンスの本文の供給（emitは借り — 呼ぶ・借りの位置へ渡すだけ。[language.md 25 節](../language.md)「借り」）。outは送りの状態で、emitに毎回mutで渡す

## Out

```sober
type Out struct {
    s internal.deflate.Stream
    n int
    lim int?
    over bool
    rm internal.mux.Mux?
    rsid int
    rslot int
    rfin bool
}
```

stream の送りの状態（圧縮する stream の符号器・送った合計・長さ既知なら length・超えたか）。ServeConn が作って stream に渡す — 利用者は中身を読み書きせず、受け取った out を emit にそのまま渡す

フィールド:

- `rm` — HTTP/2の子の送り（ファイルのキャッシュの記録から送るstreamが、本文を写さずに参照で積む — h2SendRec）: muxの記録・ストリームID・スロット。rfin = 最後のRespEndまで積んだ

## Text

```sober
@effects()
func Text(s string) Response
```

200・text/plainのレスポンス

## Delayed

```sober
@effects()
func Delayed(ms int, r Response) Response
```

rをmsミリ秒待ってから送るレスポンス（ms ≤ 0は待たない）。待つのはそのレスポンスヘッダを書く直前で、同じ接続の前のリクエストのレスポンスは先に送る。ハンドラの中でos.Sleepしてから返すのと送る時刻は同じだが、待つ間ハンドラのスタックとリクエストのregionを持たない（接続のtaskはハンドラから戻った浅い点でスリープする）。接続の期限はos.Sleepと同じく待ちを切る（[language.md 28 節](../language.md)）

```sober
return http.server.Delayed(50, http.server.Text("ok"))
```

## WithHeader

```sober
@effects()
func WithHeader(r Response, name string, value string) Response
```

r の任意ヘッダの列の末尾に name: value を1本足したレスポンス（ほかのフィールドはそのまま）。書けない名前と値は、送るときに Response のheaders と同じく panic(BadHeader):

```sober
return http.server.WithHeader(http.server.Status(http.OK), "Allow", "GET, HEAD, POST, OPTIONS")
```

## Json

```sober
@effects()
func Json(s string) Response
```

200・application/jsonのレスポンス（sは組み上がったJSON — std/jsonのPut… / Done）

## Event

```sober
type Event struct {
    event string?
    data string
    id string?
    retry int?
}
```

Server-Sent Events のイベント 1 つ（WHATWG HTML 9.2 の text/event-stream — FormatEvent で組んで stream の emit に渡す）。event = イベントの種類（nil = 書かない・受け手は message）・data = 本文（改行で行に割る）・id = 最後のイベントの番号（受け手が繋ぎ直すときに Last-Event-ID で返す — `http.server.Header(r, "Last-Event-ID")`）・retry = 繋ぎ直しの待ち（ミリ秒）

## BadEvent

```sober
type BadEvent panic {
    field string
}
```

Eventのevent / idにCR・LF・NULがある（呼び手の契約違反 — イベントの差し込みの封: 行の区切りを値に書けると、受け手に別のイベントやフィールドを足せる。panicラベル）

## FormatEvent

```sober
@effects(panic)
func FormatEvent(e Event) string
```

e の text/event-stream の 1 イベント（`event:`・`id:`・`retry:`・`data:` の行と、終わりの空行）。data は改行（LF・CRLF・CR）で割って行ごとの `data:` にする（受け手は行をLFで繋ぎ直す — 改行の種類はLFに揃う）。event / idにCR・LF・NULがあればpanic(BadEvent)。配送はレスポンスのstreamで、emit 1回 = 送り1回（[language.md 28 節](../language.md)の「SSE」— 長さ不定の stream は chunked）。心拍のコメントは `emit(mut out, bytes(": ping\n\n"))` で書ける:

```sober
http.server.Response{status: 200, contentType: "text/event-stream", cache: http.server.NoStore{}, stream: (out, emit) => {
    emit(mut out, bytes(http.server.FormatEvent(http.server.Event{event: "tick", data: "1", id: "1"})))?
    nil
}}
```

## Status

```sober
@effects()
func Status(code http.StatusCode) Response
```

本文なしのレスポンス（http.NotFound / http.MethodNotAllowed …）

## Gzip

```sober
type Gzip struct {
    level int
    fresh bool
}
```

ServeConnのcompression: の値（レスポンスのgzip — RFC 1952。levelはstd/compress/flateと同じ1〜9・0は既定の6と読む — ゼロ値 `http.server.Gzip{}` が既定）:

```sober
http.server.ServeConn(c, t, compression: http.server.Gzip{level: 6})
```

ServeConnがリクエストのAccept-Encodingを見て、レスポンスのContent-Typeが圧縮向き（text/\* かapplication/json）で本文が1024バイト以上なら、本文をgzipにしてContent-Encoding: gzipを付ける。圧縮しうるレスポンスには受けないリクエストにもVary: Accept-Encodingを付ける（同じURLのレスポンスがリクエストのヘッダで変わる — 中継のキャッシュの正しさ）。ハンドラは圧縮を知らない（middlewareと同じ位置 — リクエストごとに直列化 + 圧縮・圧縮済みのコピーをバッファしない）。0〜9の外のlevelはpanic(arg.OutOfRange)。接続ごとに直近の動的Huffmanの木を記録し（compress.gzip.History — 最初に圧縮したレスポンスで接続あたり4 KB: 記録 ≈1.5 KBが接続のページを1枚持つ）、似た本文の続く接続では木を作らずに使う:圧縮した本文は接続のリクエストの列で決まる（同じ列なら同じバイト列）・大きさは記録を使ったブロックで記録なしの1.03倍まで（ε = 0.03）。`Gzip{fresh: true}` で記録を持たない（毎回最適の木 = 今までの決定的なパス）

フィールド:

- `fresh` — true = 接続ごとの記録を持たない（毎回その本文の最適の木 = 記録なしの決定的なパス — 圧縮した本文がリクエストごとに本文だけで決まる。内容アドレスのキャッシュ等）

## WorkNoCompress

```sober
type WorkNoCompress panic
```

ServeConn の work: を compression: なしで渡した（作業域は圧縮の符号器のもの — 呼び手の契約違反。panic ラベル）

## Header

```sober
@effects()
func Header(r Request, name string) string?
```

r のヘッダ name の値（名前は大文字小文字を区別しない — 最初の一致。無ければ nil）。認証のヘッダ（Authorization・Proxy-Authorization・Cookie）は読めない（nil）— 読むインターフェースはAuthorizationとCookieだけ（認証の源の明示: 認証に届くレスポンスを共有キャッシュへ宣言する形をanalyzerが拒否する — [language.md 13 節](../language.md)の補3）

## HeaderList

```sober
@effects()
func HeaderList(r Request) []http.Field
```

rのヘッダの全部（受けた順・同じ名前の行は別の要素）。名前は小文字にする（大文字を含む名前だけコピーし、ほかはヘッダ部の上の区間）。値はヘッダ部の上の区間で、コピーしない。認証のヘッダ（Authorization・Proxy-Authorization・Cookie）は含まない。読むインターフェースはAuthorizationとCookieだけ（Headerと同じ）

## Authorization

```sober
@credential
@effects()
func Authorization(r Request) string?
```

r の Authorization ヘッダの値（認証の源 — 最初の行。無ければ nil。scheme の解釈〔Bearer / Basic〕はしない）

## Cookie

```sober
@credential
@effects()
func Cookie(r Request, name string) string?
```

r の Cookie ヘッダの name の値（認証の源 — RFC 6265 5.4 の `name=value; name2=value2` を `;` で切り、前後の空白を除いて名前がちょうど等しい〔大文字小文字を区別する〕最初の組の値。値が `"` で囲まれていれば外す。Cookie の行が 2 本以上あれば順に見る・`=` の無い組は飛ばす・デコードしない。無ければ nil）

## Query

```sober
@effects()
func Query(r Request, key string) string?
```

r の query の key の値（`k=v&…` の最初の一致・= の無い項目は値 ""・デコードしない。無ければ nil — デコードした値・同じキーの全部の組は url.ParseQuery(r.query)）

## Form

```sober
@effects()
func Form(r Request, key string) string?
```

本文（Content-Type が application/x-www-form-urlencoded のとき）の key の値（Query と同じ切り方 — `k=v&…` の最初の一致・デコードしない。form でない・本文が UTF-8 でない・無ければ nil — デコードした値・全部の組は url.ParseQuery）

## JsonDoc

```sober
@errors(json.Malformed, json.MalformedUtf8, json.TooDeep, json.DuplicateKey)
@effects()
func JsonDoc(r Request) (json.Doc, error?)
```

本文を JSON として読んだ表（std/json の Doc — 型へは `json.Decode[T](d, json.Root(d))`）FIXME(decode-generic): json.Decode の型引数には型パラメータを書けないので、T を受ける総称の包みが書けない。外れたら、本文を T へ読む JsonBody[T](r) を足す

失敗のラベル: `json.Malformed`・`json.MalformedUtf8`・`json.TooDeep`・`json.DuplicateKey`

## Handler

```sober
@scoped
type Handler func(r Request) Response
```

リクエスト1件の処理（ルートの表の行が持つ）

## Before

```sober
@scoped
type Before func(r Request) Response?
```

ハンドラの前に走るコールバック（nil = 続ける・レスポンスを返すとshort-circuit — 内側のmiddlewareとハンドラは走らない）

## After

```sober
@scoped
type After func(r Request, w Response) Response
```

ハンドラの後に走るコールバック（内側が返したレスポンスwを受けてレスポンスを返す）

## Middleware

```sober
type Middleware struct {
    before Before?
    after After?
}
```

ルートの前後に挟む処理（beforeとafterの組 — どちらも省ける）。チェーンの順は外から内: beforeは外→内、ハンドラ、afterは内→外。beforeがレスポンスを返したら、それより外のmiddlewareのafterだけを内→外で掛ける（玉ねぎの意味 — short-circuitしたmw自身と内側のafterは走らない）。nextを受けて内側を呼ぶ形（Express / Koa）は、この型では受けない。利用者の側に再帰する関数型を宣言して書く。例: examples/type\_recursive\_mw.sober

## Route

```sober
type Route struct {
    method string
    path string
    handler Handler
    middleware []Middleware
    cache Cache?
    maxBody int?
}
```

ルートの表の 1 行（method + path のパターン → ハンドラ・ルート単位の middleware）。パターンは "/" で区切ったセグメントの列:静的（`users`）・`:name`（1 セグメント — 空は不一致）・`*name`（末尾だけ — 残り全部〔0 個以上のセグメント・"/" を含む〕。値は先頭の "/" を除いた残り）。表はただのデータ — モジュールは `[]http.server.Route` を返す関数を export し、Mount / Merge で合成する（表を歩けば全ルートが見える）:

```sober
func routes() []http.server.Route {
    return http.server.Merge(
        http.server.Mount("/users", users.Routes(), []http.server.Middleware{auth}),
        []http.server.Route{http.server.Route{method: "GET", path: "/health", handler: health}})
}
t := http.server.NewTable(routes())
http.server.ServeConn(c, t)
```

フィールド:

- `cache` — この行のレスポンスの保存の方針（レスポンスがcacheを持たない2xxと304にdispatchがコピーする・レスポンスのcacheが勝つ・他の状態は既定のprivate。nil = 既定のprivate）。共有キャッシュも保存してよい方針（Fresh）を書けるのはこの行とStaticだけ（Response.cacheのフィールドの説明）
- `maxBody` — この行の要求の本文の上限（バイト）。nil = ServeConnのmaxBody。越えた要求は413で、handlerは走らない。どの行にも当たらない要求（404になる要求と、NewTableのhandlerが受ける要求）は、行の上限でなくServeConnのmaxBody（省けば16 KiB）で判定する

## Mount

```sober
@effects()
func Mount(prefix string, routes []Route, mw []Middleware) []Route
```

routes の各行の path の前に prefix を付け、mw を各行の middleware の列の先頭に足した表（純関数 — 足した mw は元の行の mw より外側で走る）。アプリ単位の middleware は `Mount("", routes, appMw)`

## Merge

```sober
@effects()
func Merge(a []Route, b []Route) []Route
```

a と b を繋いだ表

## Table

```sober
type Table struct {
    routes []Route
    tr []int
    seal tableSeal
}
```

ルートの表と、pathのセグメントの木。NewTableが起動時に1回作る値で、外では作ることも書き換えることもできない。作った後に元の[]Routeを変えても表は変わらない。節点は「/」で始まるpathのセグメントの列の接頭辞ごとに1つ（0 = 根）。節点ごとに、静的な子（散らしの表 slots）・:nameの子1つ・\*nameの子1つと、そこで終わる行の列（表の順）を持つ

フィールド:

- `tr` — 木の語の列: [ヘッダ trHdr語 | 静的な行の索引 | 静的な子の表 n語 | 節点ごとにndW語 | 行ごとに2語 | 「/」で始まらないpathの行]（行を引く関数へ列1本で渡す。表の値は接続のtaskのクロージャに捕捉されて本体のスタックフレームに写るので、欄を増やさない。索引はヘッダの直後に置き、要求ごとに通る経路が読むヘッダの語を1つにする）。ヘッダ = 索引の大きさ・静的な子の表の始まり・静的な子の表の大きさ n・節点の始まり・行の語の始まり・字面の行の始まり・字面の行の数・行の maxBody の最大（0 = 無し）・当たる行が無い要求を受ける行（k + 1・0 = 無し。NewTableのhandlerを最後の行としてroutesに置く。木と索引と字面の表には入れない）。索引 = パラメータのセグメントを含まない「/」で始まる行の、method + pathの開番地法の表（0は空、k > 0はroutes[k − 1]。同じmethodとpathの行は最初の行だけ）。字面の等しい要求には、木の深さ優先の最初の枝（静的な子だけ）が着く行と同じ行を、セグメントごとに辿らずに1回の散らしで引く。字面の行 = 「/」で始まらないpathの行の番号（字面の等しい要求にだけ一致する）。静的な子の表 = 開番地法。0は空、c > 0は節点c − 1。鍵 = (親の節点・セグメントのバイト列)。大きさは2の冪で、節点の数の2倍以上。節点 = 親・ラベルの行（routes[lab]のpathの[lo, hi)がラベル）・lo・hi・:nameの子・\*nameの子（−1 = 無し）・そこで終わる行の列の頭（k + 1・0 = 無し）。行 = 同じ節点で終わる次の行（k + 1・0 = 終わり）・\*nameで終わる行で \*name がpathの最後のセグメントなら1（0個のセグメントにも一致する）

## NewTable

```sober
@effects()
func NewTable(routes ([]Route)?, handler Handler?) Table
```

routes の表を作る。handler があれば、当たる行が無い要求（404・405・501・ターゲット "\*" の答えを返す要求）を全部 handler へ渡す。行を書かずに handler だけの表（`NewTable(handler: handle)`）は、全部の要求を handler が受ける。行のpathを「/」で区切って根から辿り、:name は名前を見ずに :name の子へ、\*name は \*name の子へ入れてその後ろを見ない（照合の規則と同じ — \*name は残りを全部受ける）。同じ形の行は同じ節点に表の順で並ぶ

## Static

```sober
@effects(panic)
func Static(prefix string, root string, precompressed bool?, cache Cache?, memory int?) []Route
```

prefix の下の GET を root の下のファイルで返すルートの表（1 行 — `GET <prefix>/*path` — Mount / Merge で合成する。prefix は "" か "/" で始まり "/" で終わらない形）:

```sober
t := http.server.NewTable(http.server.Merge(http.server.Static("/assets", "/srv/www", precompressed: true, cache: http.server.Fresh{maxAge: 31536000, immutable: true}), app()))
http.server.ServeConn(c, t)
```

ファイルの中身はメモリのキャッシュに持ち、リクエストごとにroot + pathをstatxで確かめて、記録と同じ実体（dev・ino）で大きさ・更新時刻・ctimeも同じときだけキャッシュから送る（ディスクに追従。rootの付け替えにも追従）。記録を作るのはrootの下を根の外へ出ない開き（openat2のRESOLVE\_BENEATH）で読んだときだけ。答えが開く形と違う場合: rootの中のディレクトリを、同じ実体へのハードリンクを持つ外のディレクトリを指すsymlinkに替えると、開く形は404・キャッシュは前に返した版を返す。memory: はそのrootの記録が持つバイトの上限（省略 = プロセス全体のメモリ上限の1/16で最大64 MiB・0 = 持たない・0〜4 GiBの外はStaticを呼んだ時点でpanic(arg.OutOfRange)）。上限はrootごとで、同じrootを指すStaticが複数あれば最大の値。1ファイルの上限はmemory: の1/8。rootを初めて引いたときに上限を計上に足し、常時確保している分として持つ（返さない）。足すとプロセス全体のメモリ上限を越えるなら足さず、そのrootは持たない。状態はhttp.server.Ledger()のstatic。キャッシュに持てないとき（大きいファイル・キャッシュが尽きた）は、リクエストごとにrootをio.OpenRootし、`*path` をio.OpenUnderで開いてio.Statの大きさをContent-Lengthに、本文をstreamで送る。root の外へ出ないのはカーネルの保証（io.OpenUnder — `..`・絶対パス・外を指す symlink は拒否）で、ここは path を検査しない。無い・根の外・通常のファイルでない・権限なし・`*path` が空 = 404（存在を漏らさない）・それ以外の失敗 = 500。ドットファイルも出す（root は公開するもの）。precompressed: trueならリクエストのAccept-Encodingで `<name>.br`（brを優先）か `<name>.gz` を選んで素通しし（圧縮はしない）、Content-EncodingとVary: Accept-Encoding を付ける（元の名前のファイルが無ければ 404）。Content-Type は元の名前の拡張子（mimeOf）。条件付きGET（RFC 9110 13 節）: レスポンスに弱いETag（送る実体の更新時刻と大きさ + 変種のマーク — `W/"<ns の 16 進>-<大きさの 16 進>[-br|-gz]"`）・Last-Modified・Cache-Control（cache: — 省略は Revalidate）を付け、If-Match / If-Unmodified-Since が偽なら 412・If-None-Match が一致するか、If-None-Match が無く If-Modified-Since が Last-Modified とちょうど等しければ 304（等しいだけ — 古い版へ戻したデプロイで新しい版を使い続けさせない）。304 のヘッダは ETag・Cache-Control・（precompressed なら）Vary だけ。キャッシュから送る本文は確かめた版の全体（送る間にファイルが変わっても混ざらない）。キャッシュに持てずに開いた形では、開いてから送るまでの間にファイルが差し替わったら（大きさか更新時刻が変われば）接続を閉じる。FIXME(capture-identity): 値として持つラムダ（行の handler・stream）は同一性の型（io.Root）を捕捉できないので、root をパスで受けて開き直す。外れたら、Static は開いた io.Root を受けて行のラムダに捕捉させる

## Cache

```sober
type Cache union {
    Revalidate {} @stored
    Fresh { maxAge int; immutable bool? } @shared
    Shared { maxAge int; sMaxAge int? } @shared
    NoStore {}
    Private { maxAge int? }
    Unstated {} @shared
}
```

保存の方針（Cache-Controlの値）。書く所は2つ: ルートの行（Route.cache・Staticのcache: — 全部のvariant）とレスポンス1件（Response.cache — Private / NoStore だけ）。Fresh と Shared は共有キャッシュ（CDN・中継）も保存してよい方針（`@shared`）で、ルートの行でだけ書く（共有してよいかはルート単位の宣言 — 認証に届くハンドラ・middleware のルートでの共有の宣言・認証の middleware の Mount の下の共有のルートを analyzer が拒否する — [language.md 12 節](../language.md)「出所の依存」）

variant:

- `Revalidate` — `no-cache`: 保存してよいが、使う前に毎回検証する（304で本文を送らない）。検証のリクエストは今のリクエストを送った側のヘッダを運ぶので、共有可の宣言に数えない。共有キャッシュは保存しうる（`@stored`）: 304で検証が通ると保存したヘッダを使うので、Set-Cookieとは組み合わせられない
- `Fresh` — `max-age=<maxAge>`（immutableなら `, immutable`）— maxAge秒は検証せずに使う（名前に版やハッシュを入れた資産向け・負の値は0）
- `Shared` — `public, max-age=<maxAge>`（sMaxAgeがあれば `, s-maxage=<sMaxAge>`）— 共有キャッシュにも明示で保存させる（Authorizationつきのリクエストのレスポンスも — RFC 9111 3.5。負の値は 0）
- `NoStore` — `no-store` — 保存しない
- `Private` — `private`（maxAgeがあれば `private, max-age=<maxAge>`）— 利用者のブラウザだけが保存してよい（レスポンスの既定）
- `Unstated` — 毎レスポンスのヘッダの24バイトが要らない公開のAPI向け（認証に届くルートでは書けない — 上のFresh / Sharedと同じ検査）

## Param

```sober
@effects()
func Param(r Request, key string) string?
```

rのパターンの :key / \*keyの値（dispatchが一致させたパターンとpathを並べて歩く — パターンにkeyが無い・ルーターを通らないリクエストはnil）

## ServeConn

```sober
@errors(io.NotFound, io.Closed, io.Timeout, io.Expired, io.Denied, io.Other)
@effects(block, io, panic, nondet, Stream, Handler, Before, After)
func ServeConn(c net.Conn, table Table, maxHead int?, maxBody int?, headWait int?, bodyWait int?, sendWait int?, compression Gzip?, work task.Local?, proto Proto?) error?
```

cのリクエストを順に表tのハンドラに渡してレスポンスを書く（keep-alive）。包むnet.Serve・tls.Serve・Serveが止まり始めたら、要求を待つだけの接続は閉じ、処理中の要求には答えてから閉じる（HTTP/1.1はConnection: close・HTTP/2はGOAWAY）。相手が閉じる（FIN）・Connection: close・HTTP/1.0の既定・誤りのレスポンスの後で返る（閉じるのは呼び手 — net.Serveの接続のtaskの出口）。閉じると決めて返るとき（Connection: close・HTTP/1.0の既定・誤りのレスポンス）は、平文の接続なら送りを閉じてから、相手のFINか64 KiBか約2秒まで受けを読み捨ててから返る（lingering close。閉じを決めた後に届いたデータで閉じがRSTになり、相手が応答を失わないように）。期限切れと送り・受けの失敗で返るときは読み捨てない。maxHead = リクエストのヘッダ部の上限（既定8 KiB — 超えたら431）・maxBody = 本文の上限（既定16 KiB。超えたら413。chunkの大きさの行の数がintに収まらなければ400）。ターゲットに0x80以上のバイトがあれば400（非ASCIIは%エンコードして送る）。absolute-formのターゲット（RFC 9112 3.2.2）は受け、Hostはターゲットのauthorityを使う（受けたHostは無視する）。Transfer-Encodingのchunkedに付いたパラメータは読み捨てる（Content-Lengthとの併記は400）。レスポンスヘッダにはDate（IMF-fixdate。ワーカーごとに秒が変わったときだけ作り直す値で、最大で約0.3秒古い）を書く。本文と持ち越しは接続のtaskのregionに載る。本文を待つ間の格納先は、長さの分かる本文（Content-Length・HTTP/2のcontent-length）なら本文の大きさだけ、長さの分からない本文（chunked・content-lengthの無いHTTP/2）なら倍々で伸ばすので本文の約2倍まで（最後の長さ L の2倍以下。L は本文の2倍と maxHead + maxBody の小さい方以下）。net.Serveのbudget（既定64 KiB）は接続1本の予約で、maxBodyがそれを越えてもよい（予約を越える本文は天井の空きから借りて受け、天井が埋まっていればその接続が死ぬ）。budgetを上げるのは、借りずに済ませたいときだけ。compression: はレスポンスのgzip（上のGzip — 省略 = 圧縮しない）。work: はcompression: の符号器の作業域のストレージ（ワーカー局所のlease — region-domain-pool.md 4d節）: 省略するとリクエストごとに作業域を取る（接続のtaskのregionにページとして残る — 接続の数に比例）。渡すと同じワーカーのストレージを借りる（作業域は ≈ 200 KB × ワーカーの数で接続の数に依らない・結果は同じバイト列）:

```sober
gzw := task.NewLocal((w mut compress.flate.Work) => compress.flate.NewWork(mut w))   // Serve の前に 1 回
net.Serve(l, (c net.Conn) => http.server.ServeConn(c, t, compression: http.server.Gzip{}, work: gzw))
```

work: は compression: と組みで（compression: なしの work: は panic(WorkNoCompress{}) — 呼び手の契約違反）。1 つのストレージを全部の接続で共有してよい（中はワーカーごとに分かれている）proto: は応じるプロトコル（下のProto — 省略 = H1）。H2・BothではHTTP/2（h2c — 事前知識）のストリーム1本 = 子task 1本で表のハンドラを呼ぶので、ハンドラは並行に呼ばれうる。だからハンドラは可変を捕獲できない（どのprotoでも同じ規則 — task.Spawnのラムダと同じ）

期限（相手が送り終える・受け終えるのを待つ時間の上限。単位はtask.MS・0以下は開いた時点で期限切れ・期限なしは書けない）: headWait = リクエストのヘッダ部が揃うまで（既定30秒。数え始めはServeConnに入った時刻と、前のリクエストのレスポンスを送り終えた時刻。keep-aliveの待ちを含む）・bodyWait = ヘッダ部が揃ってから本文を受け終えるまで（既定60秒）・sendWait = 送りが1バイトも進まない間隔（既定60秒）。ハンドラの実行中は効かない。期限が来たら、待っていた受け・送りがio.Timeoutで戻り、ServeConnはio.Timeoutを返す（相手には何も送らずに閉じる）。net.ServeのLedgerのプールの節のtimeoutが1増える。期限は最大で約2秒遅れて効く（早くは効かない）。scopeの期限（task.Runのdeadline:）とは別のもので、どちらも効く

失敗のラベル: `io.NotFound`・`io.Closed`・`io.Timeout`・`io.Expired`・`io.Denied`・`io.Other`
