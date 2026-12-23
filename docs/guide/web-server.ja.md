# Webサーバ

[English](web-server.md) | 日本語

`std/http/server` でHTTPのリクエストを受けてレスポンスを返す書き方を、小さな題材で順に見ていきます。題材は「外のAPIを叩いて、ログインの状態を持つ小さなWebアプリ」の、リクエストを受ける側です（外へ出ていく側は [Webクライアント](web-client.ja.md)）。

例はどれも、クライアントの役を同じプロセスの中のtaskが `std/http/client` で務めます。リポジトリの検査が例を走らせて出力を照合するためで、本物のサーバではクライアントの部分を消し、待ち受ける番地を `"0.0.0.0:8080"` などに替えるだけです。

前提: [言語ツアー](tour.ja.md) の1〜5節と、エラーの扱い（`?` と `catch`）・並列（`task.Run` / `task.Spawn`）。

## 1. 受けて返す — `http.server.Serve`

経路の表を作り、`http.server.Serve` に待ち受けの列と一緒に渡します。`Serve` はポートを開き、リクエストごとに表の当たる行の関数を呼び、返ったレスポンスを書きます。止まるまで返りません。

```sober
// examples/web_server_serve.sober
package main

// The first web server of the guide: a table of routes, one port, and one line for each way it can fail to start.
// http.server.Serve opens the port, answers each request with the row of the table that matches, and returns only when it stops

import "std/http/server"
import "std/net"

func hello(r http.server.Request) http.server.Response {
    return http.server.Text("hello")
}

func status(r http.server.Request) http.server.Response {
    return http.server.Json("{\"ok\":true}")
}

func main() {
    t := http.server.NewTable([]http.server.Route{
        {method: "GET", path: "/", handler: hello},
        {method: "GET", path: "/api/status", handler: status},
    })
    switch http.server.Serve([]http.server.Listen{{addr: ":8080"}}, t) {
    case nil: {}
    case net.AddrInUse{addr}: println("${addr} is already in use")
    case http.server.ListenDenied{addr}: println("no permission to listen on ${addr}")
    default: println("the server stopped")
    }
}
```

- 行の関数は、`http.server.Request` を受けて `http.server.Response` を返すだけです。どの行にも当たらないリクエストには、表が404か405を返します
- `Serve` が返るのは、ポートを開けなかったとき・受け付けを続けられなくなったとき・止めたときです。開けない原因は、使用中（`net.AddrInUse`）・権限が無い（`http.server.ListenDenied`）・番地の綴りの誤り（`net.MalformedAddr`）・そのほか（`http.server.ListenFailed`）に分かれ、どれも番地を持ちます
- 待ち受けは列なので、複数のポートを1つの表で動かせます（`examples/http_serve_ports.sober`）。1つでも開けなければ、1つも受けずに返ります。動き出した後に1つが失敗したら、残りも止めてから返ります
- 接続の設定（`maxBody`・`compression`・`tls`・`proto`・`conns` など）は、`http.server.Listen` の欄に書きます
- 同じユーザーの別のSoberのサーバーが使っているポートは、使用中の誤りにならず、両方が受けます（[安全性ガイド](security.ja.md)の「Soberが守らないもの」）

全部のリクエストを1つの関数で受けるときは、行の代わりに `handler:` を渡します。`ready:` は、全部のポートを開いた後に1回だけ呼ばれます。

```sober
// examples/web_server_handle.sober
package main

// One function answers every request: a table with no rows and a handler. ready: runs once, after every port is open

import "std/http/server"

func handle(r http.server.Request) http.server.Response {
    return http.server.Text("${r.method} ${r.path}\n")
}

func main() {
    t := http.server.NewTable(handler: handle)
    ls := []http.server.Listen{{addr: ":8080"}}
    e := http.server.Serve(ls, t, ready: (open) => println("listening on port ${open[0].port}"))
    if e != nil {
        println("the server stopped")
    }
}
```

### 接続を自分で受ける

接続の受け方を自分で決めるときは、`net.Serve` と `http.server.ServeConn` を使います。

`net.Serve` は待ち受けの番地（`net.Listener`）に来た接続を1本ずつ別のtaskでhandlerに渡します。handlerの中の `http.server.ServeConn` が、その接続に届くリクエストを順に `route` へ渡し、返ったレスポンスを書きます。`ServeConn` が受けるのは経路の表（`http.server.Table`）です。`http.server.NewTable(handler: route)` は、全部のリクエストを1つの関数で受ける表を作ります。表は接続を受ける前に1回だけ作ります。

```sober
// examples/web_server_hello.sober
package main

// Web サーバのガイド 1 節: net.Serve が接続 1 本 = task 1 本で受け、http.server.ServeConn がその接続のリクエストを順に route へ渡す。
// クライアント（http.client.Request）は同じプロセスの task。Serve は包む scope の期限で accept を止め、走っている接続の決着を待ってから返す

import "std/http/client"
import "std/http/server"
import "std/net"
import "std/task"

func route(r http.server.Request) http.server.Response {
    if r.method == "GET" && r.path == "/" {
        return http.server.Text("hello")
    }
    if r.method == "GET" && r.path == "/api/status" {
        return http.server.Json("{\"ok\":true}")
    }
    return http.server.Status(404)
}

// 接続 1 本の handler（net.Serve がこれを接続ごとの task で走らせる）
func app(c net.Conn, t http.server.Table) error? {
    return http.server.ServeConn(c, t)
}

func get(base string, path string) string {
    r, e := http.client.Request("${base}${path}")
    if e != nil {
        return "GET ${path}: failed"
    }
    b := string(r.body) catch ""
    return if b == "" { "GET ${path} -> ${r.status}" } else { "GET ${path} -> ${r.status} ${b}" }
}

func visit(base string) []string {
    return []string{get(base, "/"), get(base, "/api/status"), get(base, "/nope")}
}

func main() {
    e := net.Listen("127.0.0.1:0", (l) => {
        base := "http://127.0.0.1:${net.Port(l)}"
        got, _ := task.Run((s) => {
            h := task.Spawn(s, () => visit(base))
            t := http.server.NewTable(handler: route)
            // この例では 2 秒で受けを止める（本番の Serve は期限で包まない — 止めるのは SIGTERM）
            _, _ = task.Run((s2) => net.Serve(l, (c) => app(c, t)), deadline: 2000 * task.MS)
            task.Join(h)
        })
        for line <- got {
            println(line)
        }
    })
    if e != nil {
        println("listen failed")
    }
}
```

出力:

```
GET / -> 200 hello
GET /api/status -> 200 {"ok":true}
GET /nope -> 404
```

- `route` は `http.server.Request` を受けて `http.server.Response` を返すだけの関数です。`http.server.Text` / `http.server.Json` / `http.server.Status` が短いレスポンスを作ります
- 接続1本 = task 1本です。handlerが失敗を返しても、panicで死んでも、`net.Serve` はその接続を閉じて受け続けます。数は `task.Ledger()` のpoolの行（`fail` / `died`）で見られます
- `ServeConn` はkeep-aliveとパイプライン（1回の受けに入った複数のリクエスト）を扱います。ヘッダ部が上限（`maxHead:` 既定8 KiB）を超えたら431、本文が上限（`maxBody:` 既定16 KiB）を超えたら413を返して閉じます
- 相手を待つ時間にも既定で上限があります。ヘッダ部が揃うまで（keep-aliveの待ちを含む）は `headWait:` 既定30秒、本文を受け終えるまでは `bodyWait:` 既定60秒、送りが進まない間隔は `sendWait:` 既定60秒です。期限が来たら、何も送らずに閉じます
- `Request` の値（`path`・`body` など）はリクエスト1件の間だけ生きます。`route` が返ったら消えるので、リクエストをまたいで残すならコピーします
- 例は検査の都合で `net.Serve` を2秒の期限で包んで止めています。本番では包まずに走らせ続け、止めるのはSIGTERMです（11・12節）

## 2. ルーティング — `Route` と `NewTable`

ルートの表は `[]http.server.Route` の値（ただのデータ）です。`Mount` がpathの前置きとmiddlewareを足し、`Merge` が表をつなぎます。`NewTable` で作った `Table` を `ServeConn` に渡すと、リクエストに合う行のハンドラが呼ばれます。

```sober
// examples/web_server_route.sober
package main

// Web サーバのガイド 2 節: ルートの表（[]http.server.Route — ただのデータ）を Mount / Merge で合成し、NewTable で表にして ServeConn に渡す。
// /users の下には X-Token を見る middleware（before がレスポンスを返すとハンドラは走らない）。:id は Param で読む。
// 一致しない path は 404・path は合うが method が違えば 405（Allow つき）

import "std/http"
import "std/http/client"
import "std/http/server"
import "std/net"
import "std/task"

func or(s string?) string {
    return if s != nil { s } else { "-" }
}

func listUsers(r http.server.Request) http.server.Response {
    return http.server.Text("users: alice, bob")
}

func getUser(r http.server.Request) http.server.Response {
    return http.server.Text("user ${or(http.server.Param(r, "id"))}")
}

func health(r http.server.Request) http.server.Response {
    return http.server.Text("ok")
}

// X-Token の無いリクエストをここで 401 にする
func auth(r http.server.Request) http.server.Response? {
    return if http.server.Header(r, "x-token") == nil { http.server.Status(401) } else { nil }
}

func routes() []http.server.Route {
    users := []http.server.Route{
        http.server.Route{method: "GET", path: "/", handler: listUsers},
        http.server.Route{method: "GET", path: "/:id", handler: getUser}}
    return http.server.Merge(
        http.server.Mount("/users", users, []http.server.Middleware{http.server.Middleware{before: auth}}),
        []http.server.Route{http.server.Route{method: "GET", path: "/health", handler: health}})
}

func call(base string, method string, path string, token bool) string {
    hs := if token { []http.Field{http.Field{name: "x-token", value: "t"}} } else { []http.Field{} }
    r, e := http.client.Request("${base}${path}", method: method, headers: hs)
    if e != nil {
        return "${method} ${path}: failed"
    }
    allow := http.client.Header(r, "allow")
    b := string(r.body) catch ""
    tail := if allow != nil { " (allow: ${allow})" } else if b != "" { " ${b}" } else { "" }
    return "${method} ${path}${if token { " +token" } else { "" }} -> ${r.status}${tail}"
}

func visit(base string) []string {
    return []string{
        call(base, "GET", "/health", false),
        call(base, "GET", "/users/42", false),
        call(base, "GET", "/users/42", true),
        call(base, "GET", "/users/", true),
        call(base, "DELETE", "/health", false),
        call(base, "GET", "/nope", false)}
}

// n 本の接続を順に受ける
func serve(l net.Listener, n int) error? {
    rs := routes()
    t := http.server.NewTable(rs)
    mut k := 0
    for c <- net.Accept(l)? {
        http.server.ServeConn(c, t)?
        k = k + 1
        if k == n {
            break
        }
    }
    return nil
}

func main() {
    for x <- routes() {
        println("${x.method} ${x.path}")
    }
    e := net.Listen("127.0.0.1:0", (l) => {
        base := "http://127.0.0.1:${net.Port(l)}"
        got, _ := task.Run((s) => {
            h := task.Spawn(s, () => visit(base))
            _ = serve(l, 6)
            task.Join(h)
        })
        for line <- got {
            println(line)
        }
    })
    if e != nil {
        println("listen failed")
    }
}
```

出力:

```
GET /users/
GET /users/:id
GET /health
GET /health -> 200 ok
GET /users/42 -> 401
GET /users/42 +token -> 200 user 42
GET /users/ +token -> 200 users: alice, bob
DELETE /health -> 405 (allow: GET, HEAD)
GET /nope -> 404
```

- パターンは `/` で区切ったセグメントの列で、静的（`users`）・`:name`（1セグメント）・`*name`（末尾だけ — 残り全部）の3種です。値は `http.server.Param(r, "id")` で読みます
- どの行が勝つかは表の並びに依りません（静的 > `:name` > `*name`）。表を組み替えても振る舞いは変わりません
- `Middleware` は `before` と `after` の組で、どちらも省けます。`before` がレスポンスを返すと、ハンドラは走らずにそのレスポンスが返ります（例の401）。チェーンの順は外から内です（`before` は外→内、`after` は内→外）
- pathは合うがmethodが違えば405で、`Allow` ヘッダが付きます。HEADはGETの行で答えます（本文は送らない）
- 表は値なので、`for x <- routes()` で全部のルートを歩けます（例の最初の3行）

### ファイルを受ける — `http.server.Multipart`

ファイルを含むフォーム（`multipart/form-data`）は、`http.server.Multipart(r)` が部分の列に分けます。失敗は4つのラベルに分かれ、それぞれに合う状態があります。

| ラベル | 原因 | 返す状態 |
|---|---|---|
| `NotMultipart` | Content-Typeが無いか、`multipart/form-data` でない | 415 |
| `TooManyParts{limit}` | 部分の数が上限（1000）を越えた | 413 |
| `PartHeaderTooLarge{limit}` | 部分のヘッダが上限（8192バイト）を越えた | 413 |
| `MalformedMultipart` | 境界の行や部分のヘッダの形が違う・途中で終わっている | 400 |

```sober
// examples/web_server_upload.sober（抜粋）
func upload(r http.server.Request) http.server.Response {
    parts, e := http.server.Multipart(r)
    switch e {
    case nil: {
        mut names := mut []string{}
        for p <- parts {
            names = append(names, "${p.name} (${len(p.body)} bytes)")
        }
        return http.server.Text(strings.Join(freeze(names), ", "))
    }
    case http.server.NotMultipart{}: return http.server.Status(http.UnsupportedMediaType)
    case http.server.TooManyParts{limit}: return refuse(http.ContentTooLarge, "more than ${limit} parts")
    case http.server.PartHeaderTooLarge{limit}: return refuse(http.ContentTooLarge, "a part header is over ${limit} bytes")
    case http.server.MalformedMultipart{}: return http.server.Status(http.BadRequest)
    }
}
```

本文の全体の大きさは、行の `maxBody`（無ければ接続の `maxBody`）が先に見ます。越えたリクエストには413が返り、ハンドラは走りません。

## 3. 状態の置き場所 — domainか、外の保存先か

ユーザーの表のように、リクエストをまたいで変わる状態は、domainか外の保存先（DBなど）に置きます。

`net.Serve` のhandlerは、接続ごとに別のtaskで同時に走ります。表のハンドラも、HTTP/2ではストリームごとに別のtaskで走ります。そのため、net.Serveのhandlerと表のハンドラは `mut` の束縛も `mut` の中身も捕まえられません。これは `proto:` によらない規則で、checkとbuildが呼び出し点で拒否します。同じ表を2本のtaskが同時に書く形（データ競合）は、言語の約束として書けない形です。

- プロセスの中に持つなら、domainに置く。`ServeConn` を呼ぶscopeで `task.NewDomain(s, 初期値)` を作ってhandlerに捕まえさせ、読むのは `task.Read(d, (st T) => …)`、書くのは `task.Update(d, (st mut T) => …)` です。domainの本体は待たずioもしない短い更新です（カウンタ・小さな表・接続のプールの空き）。本体が書けるのは、先に確保した列の要素と、領域を伸ばさない値だけです
- 大きい表や永続させたい状態は、外の保存先に問い合わせます

7節の題材（`examples/web_login.sober`）は前者の形です。`serve` がユーザーの表のdomainと鍵を作り、`route` に渡します。表の行は名前とハッシュのバイトを先に確保した列に置き、行の数には上限があります（`maxUsers`）。

```sober
// examples/web_login.sober（抜粋）
// n 本の接続を順に受ける（ユーザーの表のdomainはこのscopeの寿命）
func serve(l net.Listener, n int) error? {
    _, e := task.Run((s) => {
        mut u := Users{n: 0, names: mut []byte{}, nlen: mut []int{}, hashes: mut []byte{}, hlen: mut []int{}, gens: mut []int{}}
        while len(u.names) < maxUsers * nameCap {
            u.names = append(u.names, byte(0))
        }
        while len(u.hashes) < maxUsers * hashCap {
            u.hashes = append(u.hashes, byte(0))
        }
        while len(u.gens) < maxUsers {
            u.nlen = append(u.nlen, 0)
            u.hlen = append(u.hlen, 0)
            u.gens = append(u.gens, 0)
        }
        users := task.NewDomain(s, u)
        k := session.KeyNew()
        serveWith(l, n, http.server.NewTable(handler: (r) => route(users, k, r))) catch 1
    })
    return e
}
```

```sober
// examples/web_login.sober（抜粋）
func route(users task.Domain[Users], k session.Key, r http.server.Request) http.server.Response {
    if r.method == "POST" && r.path == "/signup" {
        return signup(users, r)
    }
    if r.method == "POST" && r.path == "/login" {
        return logIn(users, k, r)
    }
    if r.method == "GET" && r.path == "/me" {
        name, why := whoami(users, k, r)
        return if name == "" { unauthorized(why) } else { http.server.Text("hello ${name}") }
    }
    if r.method == "POST" && r.path == "/change-password" {
        return changePassword(users, k, r)
    }
    if r.method == "POST" && r.path == "/logout" {
        return logout()
    }
    return http.server.Status(404)
}
```

ハンドラはdomainの `users` を受ける普通の関数です。domainは値として渡し、読み書きは全部 `task.Read` と `task.Update` を通します（`rowOf` は表の写しを読み、写しの上で名前を探します）。

### データベースのプールをハンドラに渡す

行のハンドラは、外側の値を捕まえられます。`pg.OpenPool` が渡すプール `p` を捕まえるには、プールの中で表を作り、`handler: (r) => item(p, r)` と書きます。

```sober
// examples/web_server_pool.sober（抜粋）
func item(p pg.Pool, r http.server.Request) http.server.Response {
    q := http.server.Param(r, "id")
    id := if q == nil { -1 } else { convert.ParseInt(q) catch -1 }
    mut name := ""
    e := pg.With(p, (c) => {
        name = nameOf(c, id) catch ""
    })
    if e != nil {
        return http.server.Status(http.ServiceUnavailable)
    }
    return if name == "" { http.server.Status(http.NotFound) } else { http.server.Text(name) }
}
```

```sober
// examples/web_server_pool.sober（抜粋）
func main() int {
    // 例: postgres://app@127.0.0.1:5432/shop
    url := os.Getenv("PG_URL") catch nil
    if url == nil {
        println("PG_URL is not set")
        return 1
    }
    mut code := 0
    e := pg.OpenPool(url, (p) => {
        t := http.server.NewTable([]http.server.Route{{method: "GET", path: "/items/:id", handler: (r) => item(p, r)}})
        if http.server.Serve([]http.server.Listen{{addr: "127.0.0.1:8080"}}, t) != nil {
            code = 1
        }
    }, size: 16)
    return if e != nil { 1 } else { code }
}
```

- プールは `pg.OpenPool` の中だけで生きます。表もサーバーもその中で作ります
- リクエストは並行に走ります。それぞれが `pg.With` で接続を1本借り、終わったら返します
- 接続を借りられないときは、`pg.With` が誤りを返します。この例では503を返しています

## 4. 本文を流す — `Response.stream`

大きなファイルや、少しずつ作る本文は、`body` の代わりに `stream` に関数を渡して送ります。`ServeConn` は `stream` を呼び、`stream` が `emit` に渡したバイト列をそのまま送ります。レスポンスヘッダは、`stream` が最初に待つか走り終えた時までに送ります。待たずに長く計算する `stream` では、ヘッダの到着が遅れます。SSEや `os.Sleep`・I/Oで待つ `stream` は、最初の待ちでヘッダが出ます。

```sober
// examples/http_stream.sober
package main

// std/http/server のレスポンスの stream（language.md 28 節 w2）: route が返す Response の stream はリクエストの path を
// 捕捉したクロージャで、ServeConn が呼ぶ（レスポンスヘッダ〔Content-Length = length〕は、stream が最初に待つか走り終えた時までに送る）。File はクロージャに捕捉させず、path を受けて stream の中で開く
// （sendFile — emit は借り: 文形 for の本体が捕捉して呼ぶ）。loopback でクライアントの子の task が Dial → リクエストを送る → レスポンスを受け続け、親の task が Accept して ServeConn に渡す。
// クライアントはサーバーと並行に読む: 読まずにサーバーの終わりを待つ形は、応答の全部がカーネルのソケットのバッファに収まることを前提にしてしまう

import "std/http/server"
import "std/io"
import "std/net"
import "std/strings"
import "std/task"

func body() string { return "streamed from a file, chunk by chunk\n" }

func sendFile(path string, out mut http.server.Out, emit func(out mut http.server.Out, b []byte) error?) error? {
    f := io.Open(path)?
    defer io.Close(f)
    for b <- io.Chunks(f)? {
        emit(mut out, io.Raw(b))?
    }
    return nil
}

func route(dir string, r http.server.Request) http.server.Response {
    return switch {
    case strings.HasPrefix(r.path, "/file/"): {
        p := dir + "/" + strings.TrimPrefix(r.path, "/file/")
        http.server.Response{status: 200, contentType: "text/plain", length: len(bytes(body())), stream: (out, emit) => sendFile(p, mut out, emit)}
    }
    default: http.server.Status(404)
    }
}

func run(dir string) error? {
    io.WriteFile(dir + "/http_stream.tmp", bytes(body()))?
    for l <- net.Listen("127.0.0.1:0")? {
        port := net.Port(l)
        // パイプライン 3 本: HEAD（ヘッダだけ — stream は呼ばない）・GET（stream）・その後ろのリクエスト（stream の後も同じ切片の残りを続けて処理する）
        all := "HEAD /file/http_stream.tmp HTTP/1.1\r\nHost: x\r\n\r\nGET /file/http_stream.tmp HTTP/1.1\r\nHost: x\r\n\r\nGET /none HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"
        got, e := task.Run((s task.Scope) => {
            x := task.Spawn(s, () => fetch(port, all))
            sv := served(l, dir)
            noted(sv, task.Join(x))
        }, deadline: 5000 * task.MS)
        if e != nil {
            println("serve failed: ${errText(e)}")
        }
        io.WriteStdout(got)?
    }
    return nil
}

// 1 本だけ受けて ServeConn に渡す（Connection: close で返る）
// クライアントの側（子のtask）: port へ繋いで rq を送り、閉じられるまでに受けた全部。誤りは中身の1語を出力に出す（飲み込まない）
func fetch(port int, rq string) []byte {
    got, e := fetchAll(port, rq)
    return if e == nil { got } else { bytes("fetch failed: ${errText(e)}\n") }
}

@errors(io.NotFound, io.Denied, io.Other, io.Timeout, io.Expired, io.Closed, net.MalformedAddr, net.MalformedHostName, net.NoHost, net.NonASCIIHost)
func fetchAll(port int, rq string) ([]byte, error?) {
    mut got := mut []byte{}
    for c <- net.Dial("127.0.0.1:${port}")? {
        net.Send(c, bytes(rq))?
        for chunk <- net.Recv(c)? {
            for x <- chunk { got = append(got, x) }
        }
    }
    return freeze(got), nil
}

// serveOne の誤りの1行（無ければ ""）
func served(l net.Listener, dir string) string {
    _, e := serveOne(l, dir)
    return if e == nil { "" } else { "serve failed: ${errText(e)}\n" }
}

// note（空でなければ1行）を b の前に置いた列
func noted(note string, b []byte) []byte {
    mut o := mut []byte{}
    for x <- bytes(note) { o = append(o, x) }
    for x <- b { o = append(o, x) }
    return freeze(o)
}

// 誤りの中身の1語（成功の経路の出力は変わらない）
func errText(e error) string {
    return switch e {
    case io.Other{errno}: "other ${errno}"
    case io.NotFound{}: "not-found"
    case io.Denied{}: "denied"
    case io.Timeout{}: "timeout"
    case io.Expired{}: "expired"
    case io.Closed{}: "closed"
    default: "other-kind"
    }
}

func serveOne(l net.Listener, dir string) (int, error?) {
    t := http.server.NewTable(handler: (r http.server.Request) => route(dir, r))
    for c <- net.Accept(l)? {
        http.server.ServeConn(c, t)?
        break
    }
    return 0, nil
}

func main() {
    e := run("out")
    if e != nil {
        println("error")
    }
}
```

出力:

```
HTTP/1.1 200 OK
Content-Type: text/plain
Cache-Control: private
Content-Length: 37
Date: Sun, 06 Nov 1994 08:49:37 GMT

HTTP/1.1 200 OK
Content-Type: text/plain
Cache-Control: private
Content-Length: 37
Date: Sun, 06 Nov 1994 08:49:37 GMT

streamed from a file, chunk by chunk
HTTP/1.1 404 Not Found
Cache-Control: private
Content-Length: 0
Connection: close
Date: Sun, 06 Nov 1994 08:49:37 GMT

```

- `length:` があれば `Content-Length`、無ければ（長さ不定）`Transfer-Encoding: chunked` で送ります。長さを宣言したのに合計が合わなければ、`ServeConn` は接続を閉じます（相手は本文の切れで知る）
- `emit` 1回が送り1回です。stdは `emit` をまたいでバッファリングしません
- 送りの状態 `out` は `stream` の仮引数として渡ってきます。`emit` を呼ぶたびに `emit(mut out, b)` と渡し返します（中身は読み書きしません）
- ファイルはクロージャに捕まえず、pathを捕まえて `stream` の中で開きます（`sendFile`）。HEADのリクエストでは `stream` を呼びません

## 5. SSE — `http.server.FormatEvent`

Server-Sent Eventsは、`text/event-stream` のレスポンスを長さ不定の `stream` で送る形です。イベントの行は `http.server.FormatEvent` で組みます。

```sober
// examples/http_sse.sober
package main

// Server-Sent Events（language.md 28 節の「SSE」）: レスポンスの stream で text/event-stream を送る。長さ不定の stream なので chunked で、
// emit 1 回 = chunk 1 つ = 送り 1 回（std は emit をまたいでバッファリングしない — イベントは組んだ順にすぐ届く）。イベントの行は http.server.FormatEvent で組む
// （data の改行は行ごとの `data:` に割る・event / id の改行は panic(BadEvent) — examples/http_sse_bad）。保存させない（cache: NoStore）。
// text/event-stream は compression: の対象外（ServeConn に compression: を渡しても圧縮しない — ヘッダに Content-Encoding も Vary も無い）。
// 繋ぎ直した受け手は最後に受けた id を Last-Event-ID で返す（http.server.Header で読む — ここではその続きから送る）。
// 長命の接続は scope の deadline の外に置く（ServeConn を deadline つきの task.Run で包むと流れが切れる）。
// ネットの代わりに recv が決まったリクエストの列を渡し、send が送りの 1 回ずつを印字する（行末の CR は外す・送りの区切りに `--`）

import "std/convert"
import "std/http/server"
import "std/net"

func show(b []byte) error? {
    mut out := mut []byte{}
    for x <- b {
        if x != '\r' {
            out = append(out, x)
        }
    }
    println("-- ${string(freeze(out)) catch "?"}")
    return nil
}

// from の次から 3 つのイベントを送る（心拍のコメントを 1 つ挟む）
func events(from int, out mut http.server.Out, emit func(out mut http.server.Out, b []byte) error?) error? {
    mut i := from + 1
    while i <= from + 3 {
        emit(mut out, bytes(http.server.FormatEvent(http.server.Event{event: "tick", data: "n = ${i}\nsquare = ${i * i}", id: convert.FormatInt(i)})))?
        if i == from + 1 {
            emit(mut out, bytes(": ping\n\n"))?
        }
        i += 1
    }
    emit(mut out, bytes(http.server.FormatEvent(http.server.Event{data: "bye", retry: 5000})))?
    return nil
}

func route(r http.server.Request) http.server.Response {
    if r.path != "/events" {
        return http.server.Status(404)
    }
    last := http.server.Header(r, "Last-Event-ID")
    from := if last != nil { convert.ParseInt(last) catch 0 } else { 0 }
    return http.server.Response{status: 200, contentType: "text/event-stream", cache: http.server.NoStore{}, stream: (out, emit) => events(from, mut out, emit)}
}

func main() {
    reqs := "GET /events HTTP/1.1\r\nHost: x\r\nAccept: text/event-stream\r\nAccept-Encoding: gzip\r\n\r\n" +
        "GET /events HTTP/1.1\r\nHost: x\r\nLast-Event-ID: 41\r\nConnection: close\r\n\r\n"
    t := http.server.NewTable(handler: route)
    e := net.Pair((c) => http.server.ServeConn(c, t, compression: http.server.Gzip{}), (c) => {
        _ = net.Send(c, bytes(reqs))
        _ = show(readAll(c))
    })
    println(e == nil)
}

// 相手が閉じるまで受けたバイト列（最後の要求はConnection: close — サーバーが応答の後に閉じる）
func readAll(c net.Conn) []byte {
    mut got := mut []byte{}
    _ = net.Recv(c, (x) => {
        for y <- x {
            got = append(got, y)
        }
    })
    return freeze(got)
}
```

出力:

```
-- HTTP/1.1 200 OK
Content-Type: text/event-stream
Cache-Control: no-store
Transfer-Encoding: chunked
Date: Sun, 06 Nov 1994 08:49:37 GMT

30
event: tick
id: 1
data: n = 1
data: square = 1


8
: ping


30
event: tick
id: 2
data: n = 2
data: square = 4


30
event: tick
id: 3
data: n = 3
data: square = 9


17
retry: 5000
data: bye


0

HTTP/1.1 200 OK
Content-Type: text/event-stream
Cache-Control: no-store
Transfer-Encoding: chunked
Connection: close
Date: Sun, 06 Nov 1994 08:49:37 GMT

35
event: tick
id: 42
data: n = 42
data: square = 1764


8
: ping


35
event: tick
id: 43
data: n = 43
data: square = 1849


35
event: tick
id: 44
data: n = 44
data: square = 1936


17
retry: 5000
data: bye


0


true
```

- `data` の改行は行ごとの `data:` に割ります。`event` と `id` に改行があるとpanic（`BadEvent`）です
- `emit` 1回がchunk 1つで、イベントは組んだ順にすぐ届きます
- 保存させないので `cache: http.server.NoStore{}` を付けます。`text/event-stream` は `compression:` の対象外です（`ServeConn` に `compression:` を渡しても圧縮しません）
- 繋ぎ直した受け手は、最後に受けた `id` を `Last-Event-ID` ヘッダで返します（`http.server.Header` で読み、続きから送る）
- 長く流す接続は期限つきのscopeの外に置きます。期限で包むと流れが期限で切れます

## 6. cookie — `SetCookie` の安全な既定

`Set-Cookie` を書けるのは `Response.cookies` のフィールドだけです。フィールドを省いた `SetCookie` のゼロ値が安全な側の既定です。

```sober
// examples/web_login.sober（抜粋）
// 世代 user.gen のトークンを cookie に載せたレスポンス
func issue(name string, user User, k session.Key, msg string) http.server.Response {
    t := session.Mint(k, name, user.gen, time.Now(), ttlSec)
    c := http.server.SetCookie{name: cookieName, value: session.Seal(t), maxAge: ttlSec}
    return http.server.Response{status: 200, contentType: "text/plain", body: bytes(msg), cookies: []http.server.SetCookie{c}}
}
```

```sober
// examples/web_login.sober（抜粋）
// この端末の cookie を消す（トークンそのものは期限まで有効 — 全部の端末を切るのは世代を進める changePassword）
func logout() http.server.Response {
    c := http.server.SetCookie{name: cookieName, value: "", maxAge: 0}
    return http.server.Response{status: 200, contentType: "text/plain", body: bytes("bye"), cookies: []http.server.SetCookie{c}}
}
```

| フィールド | 省いたとき | 意味 |
|---|---|---|
| `dangerouslyAllowHttp:` | false（`Secure` が付く） | trueで `Secure` を外す（httpの開発環境だけのオプション） |
| `dangerouslyScriptReadable:` | false（`HttpOnly` が付く） | trueで `HttpOnly` を外す（スクリプトから読ませる） |
| `sameSite:` | `Lax` | 他のサイトからのPOSTにcookieを載せない |
| `path:` | `/` | |
| `domain:` | なし（host-only） | サブドメインへ送らない |
| `maxAge:` | なし | ブラウザを閉じるまで（`0` は今あるcookieを消す — 例の `logout`） |

- 名前を `__Host-` で始めると、ブラウザは `Secure`・`Path=/`・Domainなしのcookieしか受けません。既定がその形なので、`__Host-` の名前はそのまま使えます（`dangerouslyAllowHttp` とは組めません）
- 生の `Set-Cookie` を `headers` に書くとpanic（`BadHeader`）です。cookieの値は符号化しないので、`;` や空白を含む値はbase64urlなどで包みます
- 届いたcookieは `http.server.Cookie(r, name)` で読みます

## 7. ログインとセッション — `std/session`

ここまでの部品で、ログインの状態を持つ小さなアプリを組みます。パスワードは `std/crypto/password` でハッシュにし、ログインの証明には `std/session` の世代つきのトークンを `__Host-` のcookieに載せます。

流れ:

1. `signup`: パスワードを `crypto.password.Argon2id` でハッシュにし、ユーザーの行（`User{hash, gen}`）に世代0で置きます
2. `logIn`: `crypto.password.Verify` で検証し、`issue` が `session.Mint`（持ち主・世代・期限のトークン）を `session.Seal` で文字列にしてcookieに載せます
3. `whoami`（リクエストごとの照合）: `session.Open` が形・署名・期限を見て、`session.Subject` で持ち主の行を引き、`session.Check` にその行の今の世代を渡します。持ち主を名乗る値（`Claims`）の中身は `Check` だけが入れるので、今の世代を引かずに持ち主の名前は読めません。`Claims` の値は、ゼロ値の `session.Claims{}` も含めて、packageの外では書けません。名前は `session.Who` で読みます
4. `changePassword`: 新しいハッシュに替えると同時に世代を1つ進めます。それまでに発行したトークンは、他の端末の分も全部 `Stale` になります。この端末には新しい世代のトークンを渡し直します
5. `logout`: この端末のcookieを消すだけです。トークンそのものは期限まで有効で、全部の端末を切るのは世代を進めることです

```sober
// examples/web_login.sober（抜粋）
// cookieのトークンの持ち主（nameが "" ならwhyが断る理由）
func whoami(users task.Domain[Users], k session.Key, r http.server.Request) (string, string) {
    u, why := opened(k, r)
    if u == nil {
        return "", why
    }
    return checked(u, rowOf(users, bytes(session.Subject(u))))
}
```

```sober
// examples/web_login.sober（抜粋）
// 古いパスワードを検証して新しいハッシュに替え、世代を進める（他の端末のトークンは全部Staleになる）。この端末には新しい世代のトークンを渡し直す
func changePassword(users task.Domain[Users], k session.Key, r http.server.Request) http.server.Response {
    name, why := whoami(users, k, r)
    if name == "" {
        return unauthorized(why)
    }
    oldPw := field(r, "old")
    newPw := field(r, "new")
    if oldPw == nil || newPw == nil {
        return http.server.Status(400)
    }
    row := rowOf(users, bytes(name))
    if !verifyPw(row.hash, oldPw) {
        return http.server.Response{status: 403, contentType: "text/plain", body: bytes("wrong password")}
    }
    h := crypto.password.Argon2id(newPw) catch return http.server.Status(500)
    nb := bytes(name)
    hb := bytes(h)
    next := User{hash: h, gen: row.gen + 1}
    g := next.gen
    _ = task.Update(users, (st mut Users) => store(mut st, nb, hb, g))
    return issue(name, next, k, "password changed: other sessions are revoked")
}
```

全体（後半は2台の端末の代わりのクライアントで、12本のリクエストを送ります）:

```sober
// examples/web_login.sober
package main

// ログインのセッション: パスワードのハッシュ（crypto/password）と世代つきのトークン（std/session）を __Host- の cookie に載せる。
// ユーザーの行はハッシュの隣に世代を持ち、パスワードを変えると世代が進んで、それまでに発行したトークンは全部切れる（他の端末の古い cookie も）。
// ユーザーの表はdomain（task.NewDomain）に置く: ServeConnのrouteは並行に呼ばれうる（HTTP/2のストリームごとの子task）ので、可変の表を捕獲できない。
// domainの本体は先に確保した列の要素だけを書く（名前とハッシュのバイト・長さ・世代 — 表を伸ばさない。行の数の上限はmaxUsers）。
// 後半のクライアントは 2 台の端末（laptop / phone）の代役で、cookie は値として各端末が持つ（レスポンスから http.client.CookieValue で取り出し、次のリクエストの cookies: に載せる）

import "std/crypto/password"
import "std/http"
import "std/http/client"
import "std/http/server"
import "std/net"
import "std/session"
import "std/task"
import "std/time"
import "std/url"

type User struct {
    hash string
    gen int
}

// ユーザーの表（domainの状態）: i番目の行の名前は names[i * nameCap ..] の nlen[i] バイト、ハッシュは hashes[i * hashCap ..] の hlen[i] バイト
const maxUsers = 16
const nameCap = 64
const hashCap = 160

type Users struct {
    n int
    names mut []byte
    nlen mut []int
    hashes mut []byte
    hlen mut []int
    gens mut []int
}

// 表の写し（task.Readの本体が返す — 不変の欄だけ。探しはこの上で行う）
type Snap struct {
    n int
    names []byte
    nlen []int
    hashes []byte
    hlen []int
    gens []int
}


// 表の行（見つからなければ found = false）
type Row struct {
    found bool
    hash string
    gen int
}



// 写しの中の名前nbの行
func lookup(st Snap, nb []byte) Row {
    mut at := -1
    mut i := 0
    while i < st.n {
        if st.nlen[i] == len(nb) {
            mut same := true
            mut j := 0
            while j < len(nb) {
                if st.names[i * nameCap + j] != nb[j] {
                    same = false
                }
                j += 1
            }
            if same {
                at = i
            }
        }
        i += 1
    }
    if at < 0 {
        return Row{found: false, hash: "", gen: 0}
    }
    mut hb := mut []byte{}
    mut j := 0
    while j < st.hlen[at] {
        hb = append(hb, st.hashes[at * hashCap + j])
        j += 1
    }
    return Row{found: true, hash: string(freeze(hb)) catch "", gen: st.gens[at]}
}

// 行を書く（無ければ足す — task.Updateの本体から）。gen < 0 = 足すだけ（あれば1）。結果 = 0（書いた）・1（もうある）・2（表が満杯か長すぎる）
func store(st mut Users, nb []byte, hb []byte, gen int) int {
    mut at := -1
    mut i := 0
    while i < st.n {
        if st.nlen[i] == len(nb) {
            mut same := true
            mut j := 0
            while j < len(nb) {
                if st.names[i * nameCap + j] != nb[j] {
                    same = false
                }
                j += 1
            }
            if same {
                at = i
            }
        }
        i += 1
    }
    if at >= 0 && gen < 0 {
        return 1
    }
    if len(nb) > nameCap || len(hb) > hashCap || (at < 0 && st.n >= maxUsers) {
        return 2
    }
    row := if at >= 0 { at } else { st.n }
    mut j := 0
    while j < len(nb) {
        st.names[row * nameCap + j] = nb[j]
        j += 1
    }
    j = 0
    while j < len(hb) {
        st.hashes[row * hashCap + j] = hb[j]
        j += 1
    }
    st.nlen[row] = len(nb)
    st.hlen[row] = len(hb)
    st.gens[row] = if gen < 0 { 0 } else { gen }
    if at < 0 {
        st.n += 1
    }
    return 0
}

const cookieName = "__Host-sid"
const ttlSec = 3600

// form の本文の key の値（% と + をデコードした値 — http.server.Form は生のまま）
func field(r http.server.Request, key string) string? {
    ps, e := url.ParseQuery(string(r.body) catch "")
    if e != nil {
        return nil
    }
    for p <- ps {
        if p.key == key {
            return p.value
        }
    }
    return nil
}

// 世代 user.gen のトークンを cookie に載せたレスポンス
func issue(name string, user User, k session.Key, msg string) http.server.Response {
    t := session.Mint(k, name, user.gen, time.Now(), ttlSec)
    c := http.server.SetCookie{name: cookieName, value: session.Seal(t), maxAge: ttlSec}
    return http.server.Response{status: 200, contentType: "text/plain", body: bytes(msg), cookies: []http.server.SetCookie{c}}
}

func unauthorized(why string) http.server.Response {
    return http.server.Response{status: 401, contentType: "text/plain", body: bytes(why)}
}

// cookieのトークンを開いて、subject（根の行を引く名前）を返す（開けなければ空の名前と理由）
func opened(k session.Key, r http.server.Request) (session.Unchecked?, string) {
    raw := http.server.Cookie(r, cookieName)
    if raw == nil {
        return nil, "not logged in"
    }
    u, e := session.Open(k, raw, time.Now())
    if e != nil {
        return nil, switch e {
            case session.Malformed{}: "invalid session: log in"
            case session.TagMismatch{}: "invalid session: log in"
            case session.UnknownVersion{}: "invalid session: log in"
            case session.Expired{}: "session expired: log in again"
        }
    }
    return u, ""
}

// 開いたトークンを根の行（今の世代）と照らして、認可に使える名前を返す（使えなければ空の名前と理由）
func checked(u session.Unchecked, row Row) (string, string) {
    if !row.found {
        return "", "unknown user: log in"
    }
    c := session.Check(u, row.gen) catch return "", "session revoked (the password was changed): log in again"
    who, _ := session.Who(c)
    return who, ""
}

// この端末の cookie を消す（トークンそのものは期限まで有効 — 全部の端末を切るのは世代を進める changePassword）
func logout() http.server.Response {
    c := http.server.SetCookie{name: cookieName, value: "", maxAge: 0}
    return http.server.Response{status: 200, contentType: "text/plain", body: bytes("bye"), cookies: []http.server.SetCookie{c}}
}

// 保存したハッシュとパスワードの照合。保存した値が読めないときも偽（パスワードの不一致とは別のラベルなので、運用ではここでログに出せる）
func verifyPw(stored string, pw string) bool {
    ok, e := crypto.password.Verify(stored, pw)
    return switch e {
    case nil: ok
    case crypto.password.MalformedHash{}: false
    case crypto.password.UnknownScheme{}: false
    }
}

// nbの行（task.Readで表の写しを取り、写しの上で探す）
func rowOf(users task.Domain[Users], nb []byte) Row {
    return lookup(task.Read(users, (st Users) => Snap{n: st.n, names: clone(st.names), nlen: clone(st.nlen), hashes: clone(st.hashes), hlen: clone(st.hlen), gens: clone(st.gens)}), nb)
}

// パスワードをハッシュにして、世代0の行を足す
func signup(users task.Domain[Users], r http.server.Request) http.server.Response {
    name := field(r, "name")
    pw := field(r, "password")
    if name == nil || pw == nil || name == "" {
        return http.server.Status(400)
    }
    nb := bytes(name)
    if rowOf(users, nb).found {
        return http.server.Status(409)
    }
    h := crypto.password.Argon2id(pw) catch return http.server.Status(500)
    hb := bytes(h)
    // 確かめてから書くまでに同じ名前が足されていれば409（task.Updateの中で決める）
    code := task.Update(users, (st mut Users) => store(mut st, nb, hb, -1))
    if code != 0 {
        return http.server.Status(if code == 1 { 409 } else { 507 })
    }
    return http.server.Response{status: 201, contentType: "text/plain", body: bytes("created ${name}")}
}

// パスワードを照合して、今の世代のトークンをcookieに載せる
func logIn(users task.Domain[Users], k session.Key, r http.server.Request) http.server.Response {
    name := field(r, "name")
    pw := field(r, "password")
    if name == nil || pw == nil {
        return http.server.Status(400)
    }
    row := rowOf(users, bytes(name))
    if !row.found || !verifyPw(row.hash, pw) {
        return unauthorized("wrong name or password")
    }
    return issue(name, User{hash: row.hash, gen: row.gen}, k, "welcome ${name}")
}

// cookieのトークンの持ち主（nameが "" ならwhyが断る理由）
func whoami(users task.Domain[Users], k session.Key, r http.server.Request) (string, string) {
    u, why := opened(k, r)
    if u == nil {
        return "", why
    }
    return checked(u, rowOf(users, bytes(session.Subject(u))))
}

// 古いパスワードを検証して新しいハッシュに替え、世代を進める（他の端末のトークンは全部Staleになる）。この端末には新しい世代のトークンを渡し直す
func changePassword(users task.Domain[Users], k session.Key, r http.server.Request) http.server.Response {
    name, why := whoami(users, k, r)
    if name == "" {
        return unauthorized(why)
    }
    oldPw := field(r, "old")
    newPw := field(r, "new")
    if oldPw == nil || newPw == nil {
        return http.server.Status(400)
    }
    row := rowOf(users, bytes(name))
    if !verifyPw(row.hash, oldPw) {
        return http.server.Response{status: 403, contentType: "text/plain", body: bytes("wrong password")}
    }
    h := crypto.password.Argon2id(newPw) catch return http.server.Status(500)
    nb := bytes(name)
    hb := bytes(h)
    next := User{hash: h, gen: row.gen + 1}
    g := next.gen
    _ = task.Update(users, (st mut Users) => store(mut st, nb, hb, g))
    return issue(name, next, k, "password changed: other sessions are revoked")
}

func route(users task.Domain[Users], k session.Key, r http.server.Request) http.server.Response {
    if r.method == "POST" && r.path == "/signup" {
        return signup(users, r)
    }
    if r.method == "POST" && r.path == "/login" {
        return logIn(users, k, r)
    }
    if r.method == "GET" && r.path == "/me" {
        name, why := whoami(users, k, r)
        return if name == "" { unauthorized(why) } else { http.server.Text("hello ${name}") }
    }
    if r.method == "POST" && r.path == "/change-password" {
        return changePassword(users, k, r)
    }
    if r.method == "POST" && r.path == "/logout" {
        return logout()
    }
    return http.server.Status(404)
}

// n 本の接続を順に受ける（ユーザーの表のdomainはこのscopeの寿命）
func serve(l net.Listener, n int) error? {
    _, e := task.Run((s) => {
        mut u := Users{n: 0, names: mut []byte{}, nlen: mut []int{}, hashes: mut []byte{}, hlen: mut []int{}, gens: mut []int{}}
        while len(u.names) < maxUsers * nameCap {
            u.names = append(u.names, byte(0))
        }
        while len(u.hashes) < maxUsers * hashCap {
            u.hashes = append(u.hashes, byte(0))
        }
        while len(u.gens) < maxUsers {
            u.nlen = append(u.nlen, 0)
            u.hlen = append(u.hlen, 0)
            u.gens = append(u.gens, 0)
        }
        users := task.NewDomain(s, u)
        k := session.KeyNew()
        serveWith(l, n, http.server.NewTable(handler: (r) => route(users, k, r))) catch 1
    })
    return e
}

func serveWith(l net.Listener, n int, table http.server.Table) (int, error?) {
    mut i := 0
    for c <- net.Accept(l)? {
        http.server.ServeConn(c, table)?
        i = i + 1
        if i == n {
            break
        }
    }
    return 0, nil
}

// --- ここからクライアント（端末の代役） ---

// リクエスト 1 本の結果（レスポンスの行と、Set-Cookie で渡された cookie の値 — 無ければ nil）
type Reply struct {
    line string
    cookie string?
}

func send(base string, method string, path string, cookie string?, form []url.Pair) Reply {
    hs := []http.Field{http.Field{name: "content-type", value: "application/x-www-form-urlencoded"}}
    cs := if cookie == nil { []http.client.Cookie{} } else { []http.client.Cookie{http.client.Cookie{name: cookieName, value: cookie}} }
    resp, e := http.client.Request("${base}${path}", method: method, headers: hs, body: bytes(url.FormatQuery(form)), cookies: cs)
    if e != nil {
        return Reply{line: "${method} ${path}: failed", cookie: nil}
    }
    return Reply{line: "${method} ${path} -> ${resp.status} ${string(resp.body) catch ""}", cookie: http.client.CookieValue(resp, cookieName)}
}

func pairs(kv []string) []url.Pair {
    mut ps := mut []url.Pair{}
    mut i := 0
    while i + 1 < len(kv) {
        ps = append(ps, url.Pair{key: kv[i], value: kv[i + 1]})
        i += 2
    }
    return freeze(ps)
}

// 2 台の端末でログインし、laptop でパスワードを変えると phone の古いトークンが切れる流れ（リクエストは 12 本）
func tour(base string) []string {
    mut out := mut []string{}
    none := []url.Pair{}
    out = append(out, send(base, "POST", "/signup", nil, pairs([]string{"name", "alice", "password", "correct horse"})).line)
    laptop := send(base, "POST", "/login", nil, pairs([]string{"name", "alice", "password", "correct horse"}))
    phone := send(base, "POST", "/login", nil, pairs([]string{"name", "alice", "password", "correct horse"}))
    out = append(out, "laptop: ${laptop.line}")
    out = append(out, "phone: ${phone.line}")
    out = append(out, "phone: ${send(base, "GET", "/me", phone.cookie, none).line}")
    changed := send(base, "POST", "/change-password", laptop.cookie, pairs([]string{"old", "correct horse", "new", "battery staple"}))
    out = append(out, "laptop: ${changed.line}")
    out = append(out, "phone: ${send(base, "GET", "/me", phone.cookie, none).line}")
    out = append(out, "laptop (old cookie): ${send(base, "GET", "/me", laptop.cookie, none).line}")
    out = append(out, "laptop (new cookie): ${send(base, "GET", "/me", changed.cookie, none).line}")
    out = append(out, "phone: ${send(base, "POST", "/login", nil, pairs([]string{"name", "alice", "password", "correct horse"})).line}")
    again := send(base, "POST", "/login", nil, pairs([]string{"name", "alice", "password", "battery staple"}))
    out = append(out, "phone: ${again.line}")
    bye := send(base, "POST", "/logout", again.cookie, none)
    bc := bye.cookie
    cleared := bc != nil && bc == ""
    out = append(out, "phone: ${bye.line} (cookie cleared: ${cleared})")
    out = append(out, "phone: ${send(base, "GET", "/me", nil, none).line}")
    return freeze(out)
}

func main() {
    e := net.Listen("127.0.0.1:0", (l) => {
        base := "http://127.0.0.1:${net.Port(l)}"
        got, _ := task.Run((s) => {
            h := task.Spawn(s, () => tour(base))
            _ = serve(l, 12)
            task.Join(h)
        })
        for line <- got {
            println(line)
        }
    })
    if e != nil {
        println("listen failed")
    }
}
```

出力:

```
POST /signup -> 201 created alice
laptop: POST /login -> 200 welcome alice
phone: POST /login -> 200 welcome alice
phone: GET /me -> 200 hello alice
laptop: POST /change-password -> 200 password changed: other sessions are revoked
phone: GET /me -> 401 session revoked (the password was changed): log in again
laptop (old cookie): GET /me -> 401 session revoked (the password was changed): log in again
laptop (new cookie): GET /me -> 200 hello alice
phone: POST /login -> 401 wrong name or password
phone: POST /login -> 200 welcome alice
phone: POST /logout -> 200 bye (cookie cleared: true)
phone: GET /me -> 401 not logged in
```

出力の6〜7行目が世代の効き目です。laptopでパスワードを変えた後は、phoneのcookieもlaptopの古いcookieも `Stale` で断られます。

トークンが何に備え、何に備えないか（同じ世代の中で盗まれたトークン・端末ごとの失効・鍵の漏れ・再送）は [std/session](../std/session.ja.md) の脅威モデルの箇条にあります。端末ごとに失効させたいときは、`session.Of` で読んだ `id` をアプリの表に持つ形がそこに書いてあります（`Of` は `Claims` の全フィールド — 世代・id・発行と期限の時刻 — を返します。packageの外にある `Claims` はどれも `Check` が作った値なので、`Who` と `Of` の2つ目の値はいつもtrueです）。

## 8. 注意点

- `http.server.Form` と `http.server.Query` は値をデコードしません。`a+b` や `%40` が生のまま返るので、パスワードのような値は別物になります。デコードした値は `url.ParseQuery` で読みます（例の `field`）

```sober
// examples/web_login.sober（抜粋）
// form の本文の key の値（% と + をデコードした値 — http.server.Form は生のまま）
func field(r http.server.Request, key string) string? {
    ps, e := url.ParseQuery(string(r.body) catch "")
    if e != nil {
        return nil
    }
    for p <- ps {
        if p.key == key {
            return p.value
        }
    }
    return nil
}
```

- `__Host-` のcookieはhttpsが前提です。ブラウザは `Secure` のcookieをhttpのレスポンスから受けないので、7節の例（loopbackのhttp）はブラウザでは試せません。例のクライアント（`std/http/client`）はcookieを値として持ち、`http.client.CookieValue` で取り出して次のリクエストの `cookies:` に載せます（`send`）。クライアントがcookieを運ぶふつうの形で、httpsで公開したサーバ（9節）にもそのまま使えます
- `Request` の値はリクエスト1件の間だけ生きます（1節）。リクエストをまたぐ表に入れるならコピーします

- 待ってから返すなら、ハンドラの中で `os.Sleep` せずに `http.server.Delayed(ms, 応答)` を返します。送る時刻は同じか少し早く（待ちが明けた後の実行待ちを待たない）、待つ間ハンドラのスタックとリクエストのregionを持たないので、待つ接続が多いときの常駐がkeep-aliveの接続と同じに収まります。待つのはそのレスポンスヘッダの直前で、同じ接続の前のレスポンスは先に出ます

```sober
// examples/http_delayed.sober（抜粋）
func route(r http.server.Request) http.server.Response {
    if r.path == "/slow" {
        return http.server.Delayed(20, http.server.Text("slow\n"))
    }
    return http.server.Text("hello\n")
}
```

## 9. TLSで公開する — `tls.Serve`

`http.server.Serve` で動かすなら、`http.server.Listen` の `tls:` に `tls.Load` で読んだ設定を渡すだけです。申し出るプロトコル（ALPN）は `proto:` から決まります。下は、接続を自分で受ける `tls.Serve` の形です。

httpsで公開するには `std/tls` を使います。`tls.Serve` は接続ごとにhandshakeを済ませてからhandlerを呼び、handlerが受ける接続はTLSの状態を持つ `net.Conn` で、平文の接続と同じに `http.server.ServeConn` へ渡せます（`net.Recv` / `net.Send` も暗号化して読み書きします）。

```sober
// examples/web_server_tls.sober
package main

// Web サーバのガイド 9 節: https で公開する。tls.Serve が handshake を済ませた接続だけを k に渡し、k はその接続（TLS の状態を持つ
// net.Conn）を平文の接続と同じに http.server.ServeConn へ渡す。証明書と鍵は @embed で焼き込む（起動時にファイルから読むなら tls.Load）。
// 既定の走りは設定の確認だけ。`web_server_tls live <port>` で127.0.0.1:<port> にhttpsで待ち受ける
// （試すなら curl --cacert testdata/crypto/httparena-server.crt https://localhost:<port>/ — 自己署名の証明書なので起点を足す）

import "std/http/server"
import "std/os"
import "std/tls"

@embed("testdata/crypto/httparena-server.*")
const Certs = map[string]string{}

func file(p string) string {
    v := Certs[p]
    return if v != nil { v } else { "" }
}

func route(r http.server.Request) http.server.Response {
    return if r.path == "/" { http.server.Text("hello over TLS\n") } else { http.server.Status(404) }
}

func main() int {
    cfg := tls.Parse(file("testdata/crypto/httparena-server.crt"), file("testdata/crypto/httparena-server.key")) catch {
        println("bad certificate or key")
        return 1
    }
    println("certificate and key: ok")
    args, _ := os.Args()
    if len(args) >= 3 && args[1] == "live" {
        // kのラムダの中にServeConnを直に書く（handshakeは済んでいる — cは復号した後の読み書きのインターフェース）
        t := http.server.NewTable(handler: route)
        e2 := tls.Serve("127.0.0.1:${args[2]}", tls.Alpn(cfg, []string{"http/1.1"}), (c) => http.server.ServeConn(c, t))
        return if e2 == nil { 0 } else { 1 }
    }
    return 0
}
```

出力:

```
certificate and key: ok
```

- `tls.Serve` はTLS 1.3のサーバです（X25519・AES-128-GCM / ChaCha20-Poly1305・証明書の鍵はRSAかP-256のECDSA）。既定ではTLS 1.3だけを受けます。TLS 1.2のクライアントも受けるには、`Config` を `tls.DangerouslyAllowTls12` に通します
- `tls.Serve` は `addr` で自分で待ち受けます（`net.Listen` を挟まない）。接続1本 = task 1本で、受けの約束（失敗と死の吸収・期限）は `net.Serve` と同じです
- `tls.Serve` の3つ目の引数には、`ServeConn` を直に書いたラムダを渡します。こう書くと、次の要求を待っている接続はスタックを持たずに眠り、接続1本のメモリが小さく保たれます。`ServeConn` を呼ぶだけの名前つきの関数を渡しても動作は同じですが、待っている接続ごとにスタックのページが残ります
- 証明書チェーンと鍵はPEMの文字列で `tls.Parse` に渡します。例は `@embed` で実行ファイルに焼き込んでいます。起動時にファイルから読むなら `tls.Load(certPath, keyPath)` です
- `tls.Alpn(cfg, []string{"http/1.1"})` で、ALPNで選ぶプロトコルを設定します
- TLSの接続では、`ServeConn` は受けたチャンク1つ分のレスポンスを積んで、次の受けの前にまとめて送ります（`net.Put` / `net.Flush`）。任意の引数の全部は [std/http/server](../std/http-server.ja.md) のリファレンスにあります
- 例は検査一式では設定を確認するだけで、`live <port>` で実際に待ち受けます（試し方は例の冒頭のコメント）

## 10. HTTP/2: `proto:` とALPN

`http.server.ServeConn` は既定でHTTP/1.1だけに応じます。HTTP/2にも応じるには、任意の引数 `proto:` を書きます。平文の接続ではh2c（事前知識の形。RFC 9113）、TLSの接続ではALPNで決まったh2に応じます。

| `proto:` | 平文の接続 | TLSの接続 |
|---|---|---|
| `http.server.H1`（既定） | HTTP/1.1 | HTTP/1.1 |
| `http.server.H2` | HTTP/2だけ。最初のバイトが前置きでなければGOAWAY（PROTOCOL_ERROR）で閉じる | HTTP/2 |
| `http.server.Both` | 最初の24バイトが前置きならHTTP/2、でなければHTTP/1.1 | ALPNでh2に決まればHTTP/2、それ以外はHTTP/1.1 |

### 平文の接続（h2c）

```sober
// examples/http_h2c.sober
package main

// HTTP/2（h2c — 事前知識）に応じるサーバー（ServeConnのproto:）。ストリーム1本 = 子task 1本で、遅いハンドラ（/slow）が
// 同じ接続の速いハンドラ（/fast）を止めない。引数なしでは何もしない。`live <port>` で127.0.0.1の<port>にHTTP/2とHTTP/1.1の両方（proto: Both）、
// `live <port> h2` でHTTP/2だけ（proto: H2）で応じる（scripts/h2spec.shがh2specとcurl --http2-prior-knowledgeで検査する）:
//
//     curl --http2-prior-knowledge -Z http://127.0.0.1:<port>/slow http://127.0.0.1:<port>/fast

import "std/http/server"
import "std/net"
import "std/os"

func route(r http.server.Request) http.server.Response {
    if r.path == "/slow" {
        os.Sleep(300)
        return http.server.Text("slow\n")
    }
    if r.path == "/stream" {
        return http.server.Response{status: 200, contentType: "text/plain", stream: (out, emit) => {
            _ = emit(mut out, bytes("one\n"))
            emit(mut out, bytes("two\n"))
        }}
    }
    return http.server.Text("hello ${r.path}\n")
}

// p = 応じるプロトコル: Both は前置きを見て HTTP/2 と HTTP/1.1 を選び、H2 は HTTP/2 だけに応じる
func app(c net.Conn, t http.server.Table, p http.server.Proto) error? {
    return http.server.ServeConn(c, t, proto: p)
}

func serve(port string, h2only bool) error? {
    t := http.server.NewTable(handler: route)
    for l <- net.Listen("127.0.0.1:${port}")? {
        net.Serve(l, (c) => app(c, t, if h2only { http.server.H2 } else { http.server.Both }))?
    }
    return nil
}

func main() int {
    args, _ := os.Args()
    if len(args) >= 3 && args[1] == "live" {
        return if serve(args[2], len(args) >= 4 && args[3] == "h2") == nil { 0 } else { 1 }
    }
    println("h2c server: run with live <port>")
    return 0
}
```

出力:

```
h2c server: run with live <port>
```

- `proto: http.server.Both` は、同じportでHTTP/2とHTTP/1.1の両方に応じます。`proto: http.server.H2` は、HTTP/2だけに応じます
- 平文のHTTP/2は、相手が最初からHTTP/2で話す形（事前知識）だけです。HTTP/1.1のリクエストの `Upgrade: h2c` では切り替えず、HTTP/1.1のまま応じます
- 例は検査一式では何もせず、`live <port>` で実際に待ち受けます（試し方は例の冒頭のコメント）

### TLSの上のHTTP/2

TLSの接続では、プロトコルは接続の前置きでなく、handshakeのALPNと `proto:` で決まります（RFC 9113 3.2）。受けるプロトコルは `tls.Alpn` に、サーバの好みの順で並べます。

```sober
// examples/web_server_h2.sober
package main

// Web サーバのガイド 10 節: TLS の上で HTTP/2 に応じる。tls.Alpn に受けるプロトコルをサーバの好みの順（h2 を先）で並べ、
// ServeConn を proto: Both で呼ぶ。TLS の接続では、ALPN で h2 に決まれば HTTP/2、http/1.1 に決まれば HTTP/1.1 で応じる（前置きは見ない）。
// 決まったプロトコルは tls.Protocol(c) で読める。既定の走りは設定の確認だけ。`web_server_h2 live <port>` で 127.0.0.1:<port> に https で待ち受ける
// （試すなら curl --http2 --cacert testdata/crypto/httparena-server.crt https://localhost:<port>/。自己署名の証明書なので起点を足す）

import "std/http/server"
import "std/net"
import "std/os"
import "std/tls"

@embed("testdata/crypto/httparena-server.*")
const Certs = map[string]string{}

func file(p string) string {
    v := Certs[p]
    return if v != nil { v } else { "" }
}

// 接続1本のhandler: ALPN で決まったプロトコルを読み、route がそれを返す（route は p を捕まえるだけで、可変は捕まえない）
func app(c net.Conn) error? {
    p := tls.Protocol(c)
    return http.server.ServeConn(c, http.server.NewTable(handler: (r) => http.server.Text("hello over ${p}\n")), proto: http.server.Both)
}

func main() int {
    cfg := tls.Parse(file("testdata/crypto/httparena-server.crt"), file("testdata/crypto/httparena-server.key")) catch {
        println("bad certificate or key")
        return 1
    }
    h2 := tls.Alpn(cfg, []string{"h2", "http/1.1"})
    println("certificate and key: ok, ALPN h2 first")
    args, _ := os.Args()
    if len(args) >= 3 && args[1] == "live" {
        e2 := tls.Serve("127.0.0.1:${args[2]}", h2, app)
        return if e2 == nil { 0 } else { 1 }
    }
    return 0
}
```

出力:

```
certificate and key: ok, ALPN h2 first
```

- `tls.Alpn(cfg, []string{"h2", "http/1.1"})` は、h2を申し出た相手にh2を選び、http/1.1だけを申し出た相手にはhttp/1.1を選びます。相手の申し出と重ならなければ、handshakeはno_application_protocolで終わります（RFC 7301）
- `tls.Parse` のConfigのALPNの既定はhttp/1.1だけです。TLSでHTTP/2に応じるには、`tls.Alpn` でh2を足します
- `proto: http.server.Both` は、ALPNの結果でHTTP/2とHTTP/1.1を分けます。`proto: http.server.H2` はALPNの結果によらずHTTP/2で話すので、h2だけを並べたConfigと組みにします
- `tls.Protocol(c)` は、ALPNで決まったプロトコル（`"h2"`・`"http/1.1"`、申し出が無い・合わなかった・平文の接続なら `""`）を返します
- 例は検査一式では設定を確認するだけで、`live <port>` で実際に待ち受けます

### ストリームごとに子task

HTTP/2では、ストリーム1本 = `ServeConn` の子task 1本でrouteを呼びます。遅いrouteが、同じ接続のほかのストリームを止めません。上のh2cの例では、`/slow` の300ミリ秒の待ちの間も、同じ接続の `/fast` はすぐに返ります。

routeは並行に呼ばれうるので、`mut` の束縛も `mut` の中身も捕まえられません。これは `proto:` によらない規則で、checkとbuildが呼び出し点で拒否します。リクエストをまたぐ状態の置き場所は [3節](#3-状態の置き場所--domainか外の保存先か) です。

ストリームの子が死ぬと（routeのpanic、またはプールの上限かプロセス全体のメモリ上限を越える確保）、サーバはそのストリームにRST_STREAM（INTERNAL_ERROR）を送り、接続のほかのストリームは続きます。

### クライアントの側

`http.client.Request`・`http.client.Stream`・`http.client.Open` は、httpsの行き先にALPNでh2を申し出て、サーバがh2を選べばHTTP/2で話します（1接続で1ストリームずつ）。レスポンスの形と、maxBody・redirect・セッションの規則は変わりません。httpの行き先は今までどおりHTTP/1.1だけです。使い方は [Webクライアント](web-client.ja.md) にあります。

## 11. 本番で走らせる

std/net（したがって `std/http/server` と `std/tls`）を使うプログラムは、環境に3つのことを求めます。詳しくは [インストール](install.ja.md) の「サーバを走らせる」の節にあります。

- io_uring: Dockerの既定のseccompのプロファイルはio_uringを塞ぎます。そのときSoberはepollにフォールバックして動きますが、遅くなります。受け入れられる接続の数も減ります。epollの経路では接続ごとに受信バッファの上限（約136 KiB）をメモリの天井に数えるので、待っている接続1本の数えが約20 KBから約160 KBになります（メモリ制限512 MiBで約2,700本・4 GiBで約2万4千本）。ワーカー1（`SOBER_WORKERS=1`）もepollの経路です
- memlock: Linux 5.12より前のカーネルでは、ワーカーごとのio_uringのringがユーザー全体の `RLIMIT_MEMLOCK` で数えられます。足りないと上と同じくフォールバックします
- nofile: 接続1本がファイル記述子1つです。softの上限（既定1024が多い）を見込む接続の数以上に上げます

`net.Serve` の引数で、接続の受け入れの上限を決めます。

| 引数 | 既定 | 意味 |
|---|---|---|
| `budget:` | 64 KiB | 接続1本の予約（入場はこれに `task.Fixed()` を足した量で数える。越えた分は天井の空きから借り、天井が埋まっていればその接続のtaskが死ぬ） |
| `conns:` | なし | 同時の接続の数の上限（書けば `conns × 2 × (budget + task.Fixed())` が受け入れの天井。2倍のうち1つ分は接続の子〔HTTP/2のストリームなど〕の余白。省くと本数の上限は無く、根の天井の残りから導いたバイトの天井で入場を決める） |
| `reject:` | なし | 天井に達したときに、受け付けた接続に1回だけ送って閉じるバイト列（省くと、受けた接続をランタイムの列で待たせ、入場済みの接続のうち受けの無い接続と遅い接続から切って空きを作る） |
| `region:` | 128 MiB | 接続のtaskのregion 1つの上限（超えるとその接続のtaskが死ぬ） |

根の天井は、メモリ制限（cgroupのmemory.max、無ければ物理メモリ）から常時確保している分と余白を引いた残りで、受け入れの判定はこの値と比べます。メモリが足りないときに何が起きるかは [メモリのガイド](memory.ja.md) にあります。入場を待っている接続の数は `net.Waiting()` で読めます。io_uringを使えない構成（epollの経路）でも、ランタイムの列と、接続を切って空きを作る動きは同じです。詳しくは [安全性ガイド](security.ja.md#9-資源の枯渇サービス拒否) の9節にあります。

根の天井が埋まっているときに来た新しい接続は、待たせずにすぐ閉じ、`task.Ledger()` のプールの `shed` に数えます。読まないハンドラが受信のデータを持ち続ける間は、その接続が天井を占めます。相手が送り続けるのに応答の前で長く止まるハンドラ（長い眠りや、外の呼び出しの待ち）では、カーネルの受信バッファに溜まった分が数えに入ります。そういう接続が並ぶと天井が埋まり、新しい接続は断られ続けます。ハンドラの処理には期限を置きます（`task.Run` の `deadline:` で包む）。合わせて16 KiBを越える応答を送り、相手がまだ読み切っていない接続は、送信バッファの上限（カーネルの設定 tcp_wmem の上限 + 64 KiB。既定の設定で約4.1 MiB）で天井に数えます。次のリクエストを待ち始める時点で相手が読み切っていれば数えから外れ、読み切っていなければ次に待ち始めるときか閉じるまで数えたままです。

`ServeConn` の `maxBody:` は、`budget:` を越えてもかまいません。予約を越える本文は、天井の空きから借りて受けます。`Content-Length` の本文は、受け始めるときに本文の分をまとめて借ります。天井が埋まっていれば、空きを来た順に `bodyWait:` まで待ちます。それでも入らなければ、その接続のtaskが `RegionExceeded{cause: budget}` で死にます（413ではありません）。`budget:` を上げるのは、借りずに済ませたいときだけです。

## 12. 交代の境界 — バイナリを入れ替える

新しい版のバイナリへ入れ替えるときに、今できることは次の2つです。

- SIGTERM / SIGINTで、処理中の要求に答え終えてから止まる。何も書かなくてもこう動きます。コンテナのinit（PID 1）として走らせても止まります（終了コード143 / 130）
- 新旧を同じportに重ねて立てられる。`net.Listen` はSO_REUSEPORTを立てるので、同じuidの新しいプロセスは、古いプロセスが走っている間に同じ番地で待ち受けられます。届く接続はカーネルが両方に振り分けます。新しい版を立ててから古い版を止めれば、いつもどちらかが受け付けています。古い版を止めた時にカーネルの待ち行列でまだ待っていた接続は、切れることがあります。この性質の裏側（同じuidの別のプロセスも同じ番地に入れる）は [安全性ガイド](security.ja.md#12-soberが守らないもの) にあります

止まるときの段階は3つです。前の段階が済めば、次を待たずに終わります。

1. 新しい接続を断る
2. 処理中の要求に最後まで答える。要求を待っているだけの接続は閉じます。HTTP/1.1の応答には `Connection: close` を付け、HTTP/2にはGOAWAYを送ります
3. 8秒たっても残っている接続を切る

待つ時間は `drain:` で変えられます。`drain: 0` は待ちません。期限なしは書けません。2回目のシグナルでは、すぐ終わります。

```
net.Serve(l, app, drain: 20000 * task.MS)
```

止まった後に自分の後始末を走らせるなら、`stop: os.Terminated` を書きます。`os.Terminated` はシグナルが届くまで待つ関数で、`net.Serve` は `stop:` の関数が返ると同じ段階を踏み、`nil` を返します。プロセスは `main` が返ったときに終わります。

```
e := net.Serve(l, app, stop: os.Terminated)
// ここに後始末を書く
```

`stop:` には、自分の条件を待つラムダも書けます（[`examples/net_serve_stop.sober`](../../examples/net_serve_stop.sober)）。

知っておくこと:

- 計算を続けているハンドラは、3つ目の段階でも切れません。シグナルで止まるときは、期限でプロセスごと終わります
- `http.server.ServeConn` を使わない生のTCPのハンドラは、待っていても処理中と数え、期限まで待ちます
- 終わらないstreamの応答（SSEなど）は、期限まで続いてから切れます

## 13. 何を守っているか

- リクエストのヘッダ部と本文には既定で上限がある（431 / 413）・相手を待つ時間にも既定で上限がある（`headWait:` / `bodyWait:` / `sendWait:`）・接続ごとの予約と、受け入れのメモリの合計にも上限がある
- `Set-Cookie` は型のフィールドでだけ書け、省いたフィールドは安全な側（`Secure`・`HttpOnly`・`SameSite=Lax`・host-only）。緩めるフィールドは `dangerously` の綴りでgrepで拾える
- レスポンスヘッダにCR / LFを混ぜられない（レスポンスの分割はpanic）・stdが書くヘッダ（`Content-Length` など）は書けない
- 保存の方針の既定は `Cache-Control: private`（共有キャッシュに認証つきのレスポンスを置かせない）
- 並行のhandlerどうしで `mut` の状態を共有できない（データ競合を書けない）
- セッションのトークンは署名と期限つき・世代を引かずに持ち主の値を作れない
