# Standard library guide

English | [日本語](std.ja.md)

A map of the packages you use with `import "std/<name>"`. The exact signature and description of each function are in the [standard library reference](../std/README.ja.md), generated from the doc comments in the source; each package name in the tables below links to its page. The reference is currently Japanese-first; an English version is planned for 1.0.

## I/O and environment

| Package | Purpose | Main items |
|---|---|---|
| [`std/io`](../std/io.ja.md) | Files, standard I/O, directories | `ReadFile`, `WriteFile`, `ReadStdin`, `WriteStdout`, `WriteStderr`, `ReadDir`, open files `Open` / `Close` (`defer io.Close(f)` right after) / `ReadAll`, reading slots without copying them `for c <- io.Chunks(f)?` (`Lines`, `ChunksAt` from a given offset, the bytes via `Raw`), the buffered `Writer` (`WriteString` / `WriteByte` / `Flush`). Error labels are `NotFound`, `Denied`, `Timeout`, `Expired` (after the deadline of the enclosing `task.Run` has passed), `Closed`, `Other` |
| [`std/os`](../std/os.ja.md) | Processes and the environment | `Args`, `Getenv`, `Run` (child processes), `Mkdir`, `Rename`, `ModTime`, `WriteMode`, `Sleep` |
| [`std/cli`](../std/cli.ja.md) | Command-line parsing and usage text | Declare flags, positional arguments and commands in a const table (`BoolFlag`, `StrFlag`, `IntFlag`, `ChoiceFlag`, `ListFlag`, `Positional`, `Command`, `App`); `Main` handles parsing, `--help`, `--version`, misuse messages and dispatch to commands; read values with `Str` / `Int` / `Bool` / `Pos` |
| [`std/env`](../std/env.ja.md) | A declared table of environment variables | Declare the variables a program reads in a const table (`StrVar`, `IntVar`, `BoolVar`, `Table`); `Load` reads and checks them all once at startup and returns a frozen table `Values`; `Spec` lists them ([Environment variables](env.md)) |

## Text

| Package | Purpose | Main items |
|---|---|---|
| [`std/utf8`](../std/utf8.ja.md) | Validated UTF-8 views | `Check` (validate the whole input once and get a `View`), `Str` (take a substring from a validated view without copying), `Bytes` |
| [`std/strings`](../std/strings.ja.md) | String operations | `Contains`, `HasPrefix`, `HasSuffix`, `Index`, `IndexByte`, `Count`, `LastIndex`, `Cut`, `CutLast`, `Split`, `Fields`, `TrimPrefix`, `TrimSuffix`, `TrimSpace`, `Replace`, `ToLower`, `ToUpper`, `EqualFold`, `Join`, `Clone`, UTF-8 validation `Valid`, `IndexInvalid` (error label `MalformedUtf8`) (the pieces `Cut` and friends return are not re-validated — a position that matches a separator is always a character boundary; whitespace and case are ASCII only — no Unicode case folding) |
| [`std/builder`](../std/builder.ja.md) | Building sequences | push onto a `Builder[T]` with `Push`, `PushAll`, `PushString`, and take the result with `Build` |
| [`std/convert`](../std/convert.ja.md) | Converting between numbers and strings | `FormatInt`, `ParseInt`, `ParseFloat`, `FormatFloat`, `FormatFixed`, `ParseBool`, `FormatBool` |
| [`std/hex`](../std/hex.ja.md) | Hexadecimal | `Format`, `Parse` |
| [`std/base64`](../std/base64.ja.md) | base64 (RFC 4648) | `Encode` / `Decode` (standard alphabet, padded), `EncodeUrl` / `DecodeUrl` (URL-safe alphabet, unpadded) — decoding is strict (one spelling per byte sequence) |
| [`std/url`](../std/url.ja.md) | Encoding URL components | percent-encoding `Escape` / `Unescape`, `ParseQuery` for every pair of a query string and `FormatQuery` to write one back (a repeated key gives separate pairs, `+` reads as a space) |

`string` is immutable text, and `bytes(s)` views it as a byte sequence (`[]byte`). String interpolation is `"x = ${x}"`.

## Data structures

| Package | Purpose | Main items |
|---|---|---|
| [`std/iter`](../std/iter.ja.md) | The lazy sequence `Iter[T]` | `Range`, `Slice`, `Each`, `Count`, `Sum` (consume the result of `for … yield` through a pipe) |
| [`std/sort`](../std/sort.ja.md) | Sorting | `Order` (the indices 0..n−1 in the order of a comparison closure `less(a, b)` — stable. The caller keeps the values and how to compare them) · `OrderUnstable` (same shape; faster, but makes no promise about the order of equal items — still deterministic) |
| [`std/table`](../std/table.ja.md) | Large tables (a sequence of fixed-size chunks — growing never copies) | `Push`, `Get`, `Set`, `Len` on a `Table[T]`, and `Freeze` into an immutable `Frozen[T]` |
| [`std/pool`](../std/pool.ja.md) | A lending pool looked up by handle | `Acquire`, `Release`, `Get`, `Set` |
| [`std/json`](../std/json.ja.md) | Reading and writing JSON | `Parse` gives a document `Doc`, read with `At` (a one-level view `Value`) / `Get` / `Items` / `Need*` / `ParseString`, `ParseInt`, `ParseFloat`, `ParseBool` and write with `Put*`; mapping to and from types is `json.Decode[T]` / `json.Encode[T]` (the root can be a slice); `json.Merged[A, B]` puts two structs in one object |

Slices (`[]T`) and maps (`map[K]V`) are built into the language (`append`, `len`, `freeze`, `clone` [a shallow copy, returned as mut], and a lookup `m[k]` is `T?`).

## Parallelism

| Package | Purpose | Main items |
|---|---|---|
| [`std/task`](../std/task.ja.md) | Structured concurrency | `Map`, `Run` (opens a scope — the body receives a `Scope` token) + `Spawn` + `Join` / `Gather` / `Try`, channels `NewChannel` / `Send` / `Recv` / `Close`, `Pool` (`NewPool` / `SpawnIn`), serialized updates from many tasks to one state with `Domain` (`NewDomain` / `Update` / `Read` / `Await` — section 5 of [Concurrency](concurrency.md)), and `Fixed`, the fixed cost of a task in bytes (pool ceilings are counted as count × (declaration + `task.Fixed()`)) |

Only immutable values, channels and domains can be passed to a child task. The output is the same regardless of the number of workers ([language tour, section 7](tour.md#7-parallelism--structured-concurrency-channels)).

## Numbers and randomness

| Package | Purpose | Main items |
|---|---|---|
| [`std/math`](../std/math.ja.md) | Floating-point basics | `Sqrt`, `Abs`, `Bits` / `FromBits` |
| [`std/time`](../std/time.ja.md) | Time (wall-clock `Time` and monotonic `Instant` are separate types; only `Now` reads the wall clock) | `Now`, `Mono`, `Since`, `Unix`, `Add` / `Sub`, `ToCivil` / `FromCivil`, `FormatRFC3339` / `ParseRFC3339`, `FormatHTTP` / `ParseHTTP`, time zones `LoadZone` / `ToCivilIn` / `OffsetAt` (IANA tzdata baked in) |
| [`std/uuid`](../std/uuid.ja.md) | UUIDs (RFC 9562 — versions 4 and 7) | `NewV4`, `NewV7`, `Parse`, `Format`, `Equal` |
| [`std/rand`](../std/rand.ja.md) | Deterministic pseudo-random numbers | `New` (from a seed), `Intn`, `Int62`, `Bool`, `Split` (split per parallel task) |
| [`std/hash`](../std/hash.ja.md) | Hashing | `Sha256` |
| [`std/hash/crc32`](../std/hash-crc32.ja.md) | Checksums | `Sum` (CRC-32 — the same value as gzip, zlib and PNG) |

## Compression

| Package | Purpose | Main items |
|---|---|---|
| [`std/compress/flate`](../std/compress-flate.ja.md) | DEFLATE (RFC 1951) encoder and decoder | `Encode(data, level)` (level 0–9 on the zlib scale — 6 is the usual default; the same input always gives the same bytes), `Decode(data, maxSize:)` (an output limit — always pass one for untrusted input; exceeding it gives `TooLarge`, a broken stream gives `Malformed`, and input cut short gives `Truncated`) |
| [`std/compress/gzip`](../std/compress-gzip.ja.md) | gzip (RFC 1952) encoder and decoder | `Encode(data, level)` (10-byte header + DEFLATE + CRC-32 + length — the body for HTTP `Content-Encoding: gzip`), `Decode(data, maxSize:)` (checks the CRC-32 and length, joins multiple members; errors of the wrapper are `compress.gzip.MalformedHeader`, `Truncated` and `ChecksumMismatch`) |
| [`std/compress/zlib`](../std/compress-zlib.ja.md) | zlib (RFC 1950) encoder and decoder | `Encode(data, level)` (2-byte header + DEFLATE + Adler-32. The body for HTTP `Content-Encoding: deflate`), `Decode(data, maxSize:)` (checks the header and the Adler-32; header errors are `compress.zlib.MalformedHeader`, truncation `Truncated`, an Adler-32 mismatch `ChecksumMismatch`) |

## Networking

| Package | Purpose | Main items |
|---|---|---|
| [`std/net`](../std/net.ja.md) | TCP | `for l <- net.Listen(addr)?`, `for c <- net.Accept(l)?`, `for c <- net.Dial(addr)?` (closed when the body exits), `for chunk <- net.Recv(c)?`, `Send`, `Serve` (one task per connection), and `Waiting` (the number of connections the Serves of this process keep waiting, and the sum of the queue sizes) |
| [`std/http`](../std/http.ja.md) | HTTP vocabulary shared by the server and the client | `Field` (one header), `StatusCode` and its typed consts (`http.OK` …), `BadHeader` |
| [`std/http/server`](../std/http-server.ja.md) | HTTP server (HTTP/1.1 by default; HTTP/2 with `proto:`) | `Serve` (runs a list of listeners over one route table: TLS, HTTP/2, several ports), `ServeConn` (on a net connection — also the TLS connection that tls.Serve hands over; `proto:` for HTTP/2), `SetCookie` (Response.cookies — Secure / HttpOnly / SameSite=Lax by default), `Request` / `Response`, `Text` / `Json` / `Status` / `WithHeader`, `Header` / `Query` / `Form` / `Multipart` (file uploads) / `JsonDoc`, a router `Route` + `Mount` / `Merge` / `NewTable` / `Param`, `Middleware` (`Before` / `After`), gzip and streamed responses |
| [`std/http/client`](../std/http-client.ja.md) | HTTP client (over https it also offers HTTP/2 through ALPN; TLS is always verified — 1.3 only by default) | Holds no state. `Request(url, method:, headers:, body:, cookies:, policy:)` per request; `Policy`, a plain data value (the zero values are the safe defaults: an 8 MiB body limit, a 30 s deadline, 10 redirects; `extraRoots` for a private PKI via `tls.ParseRoots`, `proxy` via `ParseProxy` / `proxyAuth`, `dangerouslyAllowTls12`); cookies are values (read with `CookieValue`, sent with `cookies:`); `for part <- http.client.Stream(url)?` to receive the body in pieces, and `Send` inside a keep-alive `Open` (Session is an identity type). Errors are `NoHost`, `HandshakeFailed`, `Timeout`, `TooManyRedirects`, `InsecureRedirect`, `MalformedRedirect`, `BodyTooLarge`, `Closed`, `MalformedUrl`, `CrossOrigin` (from Send), `MalformedResponse`, `ProxyRefused`, `MalformedProxyResponse`, `MalformedProxy` (from ParseProxy) |
| [`std/tls`](../std/tls.ja.md) | TLS 1.3 server (`DangerouslyAllowTls12` also accepts 1.2 clients) | `Serve` (hands over only connections whose handshake is done — the connection is a `net.Conn`, and `net.Recv` / `net.Send` / `net.Put` + `net.Flush` encrypt what they read and write), a `Config` from `Load` / `Parse` (the leaf key is RSA or P-256 ECDSA), `Alpn` to change the accepted ALPN and `Protocol` to read the negotiated one; `ParseRoots` makes the `Roots` a client adds to its trust anchors (errors `MissingCertificate`, `MalformedCertificate` and the `crypto.pem` labels). `Serve` absorbs the handshake errors (`HandshakeFailed`, `Closed`) |
| [`std/pg`](../std/pg.ja.md) | PostgreSQL client (wire protocol 3.0 — TLS 1.3 + SCRAM-SHA-256-PLUS by default) | `Open` (a connection `Conn`), `Exec` / `Query` / `Script` (the SQL text sits in a const slot), reading rows with `Col*`, transactions with `Tx`, a connection pool with `OpenPool` / `With` ([PostgreSQL](postgres.md)) |

## Cryptography

| Package | Purpose | Main items |
|---|---|---|
| [`std/crypto`](../std/crypto.ja.md) | Constant-time helpers and OS randomness | `Equal`, `NonZero`, `Select`, `Wipe`, `Rand`, `RandIntn` (cryptographically random integers — deterministic ones are in std/rand) |
| [`std/crypto/aesgcm`](../std/crypto-aesgcm.ja.md) / [`std/crypto/chacha20poly1305`](../std/crypto-chacha20poly1305.ja.md) | AEAD | `Seal` / `Open`, `Prepare` (expand the key once) + `SealTo` / `OpenAt` (aesgcm needs AES-NI — `Available`) |
| [`std/crypto/chacha20`](../std/crypto-chacha20.ja.md), [`std/crypto/poly1305`](../std/crypto-poly1305.ja.md) | Stream cipher and MAC | `XorKeyStream`, `Sum` / `SumAead` |
| [`std/crypto/sha256`](../std/crypto-sha256.ja.md), [`std/crypto/hmac`](../std/crypto-hmac.ja.md), [`std/crypto/hkdf`](../std/crypto-hkdf.ja.md) | Hash, MAC, key derivation | `New` / `Write` / `Sum`, `Sum256`, `Extract` / `Expand` |
| [`std/crypto/password`](../std/crypto-password.ja.md) | Password storage hashes and verification (the writer names the scheme — pick Argon2id for new systems) | `Argon2id`, `Bcrypt`, `Pbkdf2`, `Verify`, `NeedsRehash` |
| [`std/crypto/x25519`](../std/crypto-x25519.ja.md), [`std/crypto/rsa`](../std/crypto-rsa.ja.md) | Key agreement and signatures | `Base` / `Shared`, `ParsePKCS8` / `SignPSS` / `VerifyPSS` |
| [`std/crypto/pem`](../std/crypto-pem.ja.md) | Reading PEM | `Parse` |

## Testing

| Package | Purpose | Main items |
|---|---|---|
| [`std/quick`](../std/quick.ja.md) | Property-based testing | Draw values from a choice source `Src` (`New` / `Named` / `Seed`) — `Int`, `Bool`, `Pick`, `Elem`, `Bytes`, `String`, `Runes`, `Slice`; `Check` calls the property once per trial; `Assume` (discard a trial); counterexamples are shrunk before printing |
| [`std/testing`](../std/testing.ja.md) | Behind `assert` | The failure label `AssertFailed` and the printer `Report` (`assert(e)` / `assert(e, label)` are used in `_test.sober` files — no import needed) |
| [`std/testing/cell`](../std/testing-cell.ja.md) | Where a test double keeps its state | `Get` / `Set` / `Update` on a const handle `Cell[T]{init: …}` (only `_test.sober` and `_double.sober` files can import it) |

For a worked example, see [Writing tests](testing.md).

## Other

| Package | Purpose |
|---|---|
| [`std/layout`](../std/layout.ja.md) | Helpers for declaring binary layouts (`@layout`) |
| [`std/binary`](../std/binary.ja.md) | Reading bytes a word at a time (`Load64` — 8 bytes, little-endian) and appending a word (`AppendWord`) |
| [`std/arg`](../std/arg.ja.md) | The panic label `OutOfRange` that std shares for argument range violations (passing a value out of range is the caller's bug) |
