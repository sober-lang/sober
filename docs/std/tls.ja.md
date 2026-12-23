# std/tls

日本語

`import "std/tls"`

TLS 1.3 のサーバ（RFC 9846 — X25519・AES-128-GCM / ChaCha20-Poly1305・葉の鍵は RSA〔署名は RSA-PSS〕か P-256 の ECDSA・resumption / 0-RTT なし・DangerouslyAllowTls12 で TLS 1.2 のクライアントも受ける〔既定は 1.3 だけ〕）。tls.Serve(addr, cfg, k) は net.Serve と同じ受け付けのループ（std/internal/conn）で、handshake が済んだ接続だけを k に渡す（handshake 中の接続を利用者に触らせない）。kへ渡す接続はTLSの状態を持つnet.Conn（net.Recv / net.Send / net.Put / net.Flushが暗号化して読み書きする — 平文の接続と同じ関数・同じ規則。breakで抜けた後も、次のnet.Recvが続きを読む）。受けの誤りはnetのラベル（相手のfatal alert・閉じた後 = io.Closed・壊れたrecord = io.Other{errno: 71}）。handshakeの誤り（HandshakeFailed〔alertの種はフィールド〕・Closed）はServeの中で吸収する（alertを送って閉じ、kは呼ばない）。信頼の起点の値 Roots（ParseRoots が作る — 私的 PKI の CA を足すとき std/http/client の Policy の extraRoots: に渡す）もここに住む

## HandshakeFailed

```sober
type HandshakeFailed error {
    alert int
}
```

handshake が失敗した（alert = 送った alert の番号 — RFC 9846 6）

## Closed

```sober
type Closed error
```

handshakeの途中で接続が閉じた（相手の切断・転送路の失敗）

## Config

```sober
type Config struct {
    chain [][]byte
    key crypto.rsa.PrivateKey?
    ec []byte
    alpn []string
    allow12 bool
    seal configSeal
}
```

サーバの設定（Load / Parseが作る — 証明書のチェーン・葉の鍵・受けるALPN）

フィールド:

- `key` — 葉の鍵が RSA ならその鍵（nil = ec の ECDSA）
- `ec` — 葉の鍵が P-256 の ECDSA ならそのスカラー（空 = key の RSA）

## Roots

```sober
type Roots struct {
    certs []internal.x509.Cert
    seal rootsSeal
}
```

足す信頼の起点（ParseRoots が作る — 封の型。中身は読めた CERTIFICATE の列）

## MissingCertificate

```sober
type MissingCertificate error
```

PEMにCERTIFICATEのチャンクが1つも無い（Parseの証明書のチェーン・ParseRootsの起点）

## MissingKey

```sober
type MissingKey error
```

Parseの鍵のPEMにチャンクが1つも無い

## MalformedCertificate

```sober
type MalformedCertificate error {
    index int
}
```

CERTIFICATEのチャンクのDERが証明書の形でない。index = PEMの中のCERTIFICATEのチャンクの番号（0から）

## Parse

```sober
@errors(crypto.pem.MissingEnd, crypto.pem.MalformedBase64, MissingCertificate, MissingKey, crypto.rsa.MalformedKey, crypto.rsa.NotRsaKey, crypto.rsa.KeyTooSmall, crypto.rsa.InvalidKey)
@effects()
func Parse(certPem string, keyPem string) (Config, error?)
```

PEMの証明書のチェーン（CERTIFICATEが1つ以上 — 葉が先頭）とPKCS#8の鍵のConfig（ALPNの既定 = http/1.1 — 変えるならAlpn）。鍵は RSA か P-256 の ECDSA で、種類から署名とTLS 1.2のスイートの集合が決まる（ECDSA の鍵 = ECDHE-ECDSA のスイート・ecdsa\_secp256r1\_sha256）。どちらとしても読めなければ crypto.rsa のラベル

失敗のラベル: `crypto.pem.MissingEnd`・`crypto.pem.MalformedBase64`・[`MissingCertificate`](#missingcertificate)・[`MissingKey`](#missingkey)・`crypto.rsa.MalformedKey`・`crypto.rsa.NotRsaKey`・`crypto.rsa.KeyTooSmall`・`crypto.rsa.InvalidKey`

## ParseRoots

```sober
@errors(crypto.pem.MissingEnd, crypto.pem.MalformedBase64, MissingCertificate, MalformedCertificate)
@effects()
func ParseRoots(pem string) (Roots, error?)
```

PEMの文字列pemのCERTIFICATEのチャンクを全部読んだ信頼の起点（私的PKIのCA — 外部ファイルを読むインターフェースは作らない。PEMの誤りは crypto.pem のラベル・証明書として読めないチャンクは MalformedCertificate{index}・CERTIFICATEが無ければ MissingCertificate）

失敗のラベル: `crypto.pem.MissingEnd`・`crypto.pem.MalformedBase64`・[`MissingCertificate`](#missingcertificate)・[`MalformedCertificate`](#malformedcertificate)

## Alpn

```sober
@effects()
func Alpn(cfg Config, alpn []string) Config
```

受ける ALPN をサーバの好みの順 alpn に替えた Config（空 = ALPN を使わない。相手の申し出と重ならなければ no\_application\_protocol — RFC 7301）

## DangerouslyAllowTls12

```sober
@effects()
func DangerouslyAllowTls12(cfg Config) Config
```

TLS 1.2 のクライアントも受ける Config（既定は 1.3 だけ）。古いクライアント（Windows 7 / 8.1 の IE 11・古い Safari・Java 7 / 8・Android 4.4 ほか）を繋ぐための opt-in で、1.3 を申し出る相手は今までどおり 1.3。1.2 の道は CBC（MAC-then-encrypt）と RSA 鍵交換（前方秘匿なし）のスイートを含む — 知られた攻撃の面は定数時間の処理・暗黙の拒否・降格の番兵で塞ぐが、1.3 だけの既定より危うい面を持つことを、綴りの dangerously で呼び手に引き受けさせる。ALPN で h2 に決まった接続は ECDHE + AEAD のスイートだけ。再開・再交渉・圧縮・SSL 3.0〜TLS 1.1 は持たない

## Load

```sober
@errors(crypto.pem.MissingEnd, crypto.pem.MalformedBase64, MissingCertificate, MissingKey, crypto.rsa.MalformedKey, crypto.rsa.NotRsaKey, crypto.rsa.KeyTooSmall, crypto.rsa.InvalidKey, strings.MalformedUtf8, io.NotFound, io.Denied, io.Other, io.Timeout, io.Expired)
@effects(io, nondet)
func Load(certPath string, keyPath string) (Config, error?)
```

Parse のファイル版（certPath / keyPath を読む）

失敗のラベル: `crypto.pem.MissingEnd`・`crypto.pem.MalformedBase64`・[`MissingCertificate`](#missingcertificate)・[`MissingKey`](#missingkey)・`crypto.rsa.MalformedKey`・`crypto.rsa.NotRsaKey`・`crypto.rsa.KeyTooSmall`・`crypto.rsa.InvalidKey`・`strings.MalformedUtf8`・`io.NotFound`・`io.Denied`・`io.Other`・`io.Timeout`・`io.Expired`

## Serve

```sober
@errors(net.MalformedAddr, net.AddrInUse, io.Closed, io.Timeout, io.Expired, io.Denied, io.Other)
@effects(block, io, panic, nondet)
func Serve(addr string, cfg Config, k func(c net.Conn) error?, budget int?, conns int?, reject string?, region int?, headWait int?, stop (func())?, drain int?) error?
```

addr で待ち受け、接続ごとに handshake を済ませてから k を走らせる（接続 1 本 = task 1 本 — net.Serve と同じ admission・k の失敗と死は吸収）。handshake の失敗は alert を送って閉じ、k は呼ばない。k が返ったら（error を返しても）close\_notify を送って閉じる。k が死んだときは close\_notify を送らずに閉じるconns・reject・regionはnet.Serveへそのまま（意味も既定もnet.Serveと同じ）。budgetは接続1本の宣言（既定 64 KiB）にwaitStackを足してnet.Serveへ渡す。drain・stopもnet.Serveと同じ（止めるときに閉じる接続には、close\_notifyを送ってから閉じる）。headWait = 接続を受けてからhandshakeが済むまでの上限（task.MS・既定30秒・0以下は開いた時点で期限切れ）。期限が来たら何も送らずに閉じ、kは呼ばない。kの中のhttp.server.ServeConnは、入った時刻から自分のheadWait: を数える（handshakeの分は数えない）kは接続のtaskの本体に展開される。kのラムダの中にhttp.server.ServeConnを直に書くと、要求を待つ接続はスタックを持たずに眠る（net.Serveと同じ）。名前つきの関数を呼ぶだけのkでは、待ちがその関数の中になり、待っている接続ごとにスタックのページが残る

失敗のラベル: `net.MalformedAddr`・`net.AddrInUse`・`io.Closed`・`io.Timeout`・`io.Expired`・`io.Denied`・`io.Other`

## ServeOn

```sober
@errors(io.Closed, io.Timeout, io.Expired, io.Denied, io.Other)
@effects(block, io, panic, nondet)
func ServeOn(lfd int, cfg Config, k func(c net.Conn) error?, budget int?, conns int?, reject string?, region int?, backlog int?, headWait int?, stop (func())?, drain int?) error?
```

Serve の受け付けの所だけ（lfd = net.ListenOn の待ち受け）。std の外からは呼べない（loader が拒否する — 利用者は fd を持たない）

失敗のラベル: `io.Closed`・`io.Timeout`・`io.Expired`・`io.Denied`・`io.Other`

## Overflow

```sober
type Overflow panic
```

方向のワードの列が席に入らない（stdの内部の約束違反 — panicラベル）

## Protocol

```sober
@effects()
func Protocol(c net.Conn) string
```

cのALPNで決まったプロトコル（"h2"・"http/1.1"。申し出が無い・合わなかった・平文の接続は ""）
