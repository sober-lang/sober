# Changelog

This file records user-facing changes per public release. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versions follow [Semantic Versioning](https://semver.org/) (no backward-compatibility promise while on 0.x).

## v0.7.13 (2026-12-23)

### Changes that need a rewrite

Each entry shows the old form and the new form, one line each.

Receiving a sealed type of another package with `v, e := f()` now gives a `T?`. A sealed type is a struct with a field of a non-public type of its package, such as `utf8.View`, `json.Doc` or `session.Claims`. The same holds for a type that holds one by value and for a value of a type parameter. The value is nil when the call failed. This also covers `v, _ := f()`, `f() |> g(_, _)`, and the results of `task.Run` and `task.Await`. A value received with `f()?`, `f() catch …` or `case v, nil:` is still a `T`.

- Before: `v, e := utf8.Check(b)` followed by `if e != nil { … }`
- After: `v, e := utf8.Check(b)` followed by `if v == nil { … }`, or `v := utf8.Check(b)?`

A sealed type has no zero value outside its package. `T{}` cannot be written there, and a literal cannot leave out a field that holds a sealed type by value.

- Before: `type R struct { v utf8.View }` and `R{}`
- After: `type R struct { v utf8.View? }` and `R{}`

These types are now sealed: `crypto.aescbc.Key`, `crypto.aesgcm.Key`, `crypto.chacha20poly1305.Key`, `crypto.sha256.State`, `pg.Row`, `quick.Src`, `rand.Rand`, `task.Local`, `time.Zone` and `tls.Config`. The functions of `crypto.aesgcm` and `crypto.chacha20poly1305` that take a `Key` (`SealTo`, `SealInto`, `OpenAt`, `OpenAtInto`) no longer return a key-length error; `Prepare` rejects a key of the wrong length.

- Before: `crypto.aesgcm.Key{ctx: …}`, `rand.Rand{}`
- After: `crypto.aesgcm.Prepare(key)?`, `rand.New(seed)`

`pool.Scratch` keeps the address of its storage in a new sealed type, `pool.Home`. The field `blk` is gone, and `home` is now a `Home?`.

- Before: `pool.Scratch{blk: …, home: …}`
- After: `pool.Scratch{}` (the lease machinery fills in the address)

In a `switch`, a case for a non-nil error takes `_` as its value pattern. A switch with no nil case was accepted by mistake.

- Before: `switch f() { case v, e: … }`
- After: `switch f() { case v, nil: … case _, e: … }`

A wait that passes its own limit now fails with `io.Timeout`. This covers `wait:` of `task.Await`, `Policy.timeout` of `pg`, and the wait for a free connection in `pg.With`. `io.Expired` is returned only when the deadline of the enclosing `task.Run` has passed.

- Before: retry on `case io.Expired{}:`
- After: retry on `case io.Timeout{}:` and leave the loop on `case io.Expired{}:`

`cli.Format` takes the argument list instead of the failed `Parsed`. The messages are unchanged.

- Before: `cli.Format(app, parsed, e)`
- After: `cli.Format(app, args, e)`

`sober build`, `run` and `test` reject a program that waits inside the body of a domain call. `sober check` already did. The body of `task.Update`, `task.Read` and `task.Await` (and its `when:`) is rejected when it can reach another domain, a channel, a child task or io that waits. The functions it calls are followed.

- Before: `task.Update(a, (st mut St) => { st.n += task.Read(b, (q St) => q.n); st.n })`
- After: `n := task.Read(b, (q St) => q.n)` followed by `task.Update(a, (st mut St) => { st.n += n; st.n })`

`sober build`, `run` and `test` reject the forms that can carry a domain out of its scope. `sober check` already did. A lambda that captures a domain can be kept as a value only if its named function type is marked `@scoped` (see Language).

- Before: a lambda kept as a value of `type H func(k int) int` captures a domain
- After: `@scoped type H func(k int) int`, or pass the domain as an argument

`sober build`, `run` and `test` reject a program that writes the state of a domain from a body that only reads it (the body of `task.Read` and `when:` of `task.Await`). Passing the state from there to a function whose parameter holds a mut slice or map inside is rejected too, even if the function only reads. `sober check` already did. Use `task.Update` to write. To read, write the code in the body, or pass only the values it needs. See "Fixed: security and safety" for the reason.

- Before: `func count(rows []Row) int { return len(rows) }` (`Row` holds a mut slice) and `task.Read(d, (st St) => count(st.rows))`
- After: `task.Read(d, (st St) => len(st.rows))`

The result type of `task.Await` cannot contain a function value or a union, because there is no zero value to return on failure. `task.Run` already had this rule.

- Before: the body's value is a union `U`
- After: make the body's value a `U?`

`sober check` rejects branches on a secret value in more forms: a `for` over a generator that can fail, and values that came through `task.Run`, `task.Spawn` / `task.Join`, `task.Map`, a `task.Domain` or a channel. The timing of all of them depends on the secret. Channels are not told apart: once a secret is sent on any channel of the program, what is received on every channel counts as secret.

- Before: `for x <- each(k)? { if x == 0 { … } }`
- After: rewrite it in constant-time form without the branch, or pass the public value without a channel

`http.server.ServeConn` takes a route table, `http.server.Table`, as its second argument instead of a function. We recommend building the table once, before accepting connections, and sharing it. Building it for each connection also works, but costs that work and memory for every connection. `http.server.Dispatch` is no longer public; `ServeConn` looks up the table.

- Before: `net.Serve(l, (c) => http.server.ServeConn(c, (r) => http.server.Dispatch(t, r)))`
- After: `net.Serve(l, (c) => http.server.ServeConn(c, t))`

Code that handled every request with one function passes a table with only `handler:`. Code that chose a function or a table by path prefix writes one table with row patterns such as `/files/*rest`.

- Before: `net.Serve(l, (c) => http.server.ServeConn(c, route))`
- After: `t := http.server.NewTable(handler: route)`, then `net.Serve(l, (c) => http.server.ServeConn(c, t))`

`net.Listen` and `tls.Serve` return `net.AddrInUse{addr}` when the port is in use. `io.Closed` and `io.Timeout`, which could not happen, are gone from the errors of `net.Listen`. Update each `switch` without `default` and each function that declares `@errors`.

- Before: check in `case io.Other{errno}:` whether `errno` is 98
- After: `case net.AddrInUse{addr}:`

Error labels now say what went wrong. Labels that mixed causes needing different handling are split. Code that names a label needs the new name, and a `switch` that listed every label needs the split ones added. A wrong password in `pg` still arrives as the server's response with code 28P01.

- Before: `case pg.Server{…}:`
- After: `case pg.ErrorResponse{…}:`

| Package | Before | After |
|---|---|---|
| `base64`, `hex`, `uuid` | `Bad` | `Malformed{pos}` |
| `cli` | `BadValue` | `InvalidValue` |
| `compress/flate` | `Bad` | `Malformed`, `Truncated` |
| `compress/gzip` | `Bad` | `MalformedHeader`, `Truncated`, `ChecksumMismatch` |
| `convert` | `BadInt`, `BadFloat`, `BadBool` | `MalformedInt{pos}`, `MalformedFloat{pos}`, `MalformedBool` |
| `crypto/aescbc` | `BadSize` | `WrongKeyLength`, `WrongIvLength`, `NotBlockAligned`, `SliceOutOfRange` |
| `crypto/aesgcm`, `crypto/chacha20poly1305` | `BadSize` | `WrongKeyLength`, `WrongNonceLength`, `Truncated`, `SliceOutOfRange` |
| `crypto/aesgcm`, `crypto/chacha20poly1305` | `Auth` | `TagMismatch` |
| `crypto/password` | `BadParams` | `CostOutOfRange` |
| `crypto/password` | `Bad` | `MalformedHash`, `UnknownScheme` |
| `crypto/pem` | `Bad` | `MissingEnd{label}`, `MalformedBase64` |
| `crypto/rsa` | `BadKey` | `MalformedKey`, `NotRsaKey`, `KeyTooSmall`, `InvalidKey` |
| `crypto/rsa` | `BadSize` | `KeyTooSmall` |
| `env` | `BadValue`, `BadUtf8` | `InvalidValue`, `MalformedUtf8` |
| `http/client` | `Dns` | `NoHost` |
| `http/client` | `Tls` | `HandshakeFailed` |
| `http/client` | `BadUrl` | `MalformedUrl`, `MalformedRedirect` (a bad `Location` from the server), `CrossOrigin` (another origin given to `Send`) |
| `http/client` | `BadResponse` | `MalformedResponse`, `MalformedProxyResponse` |
| `http/client` | `BadProxy` | `MalformedProxy` |
| `http/server` | `BadMultipart` | `NotMultipart` (answer 415), `TooManyParts{limit}` (413), `PartHeaderTooLarge{limit}` (413), `MalformedMultipart` (400) |
| `json` | `BadJson{pos, kind}` | `Malformed{pos}`, `MalformedUtf8{pos}`, `TooDeep{pos}`, `DuplicateKey{pos}` (the `kind` constants are gone) |
| `net` | `Bad` | `MalformedAddr{addr}`, `MalformedHostName{name}` (`Dial`) |
| `pg` | `Auth` | `UnsupportedAuthMethod{code}`, `ChannelBindingMissing`, `ServerSignatureMismatch`; SCRAM protocol errors are `ProtocolViolation` |
| `pg` | `Server{…}` | `ErrorResponse{…}` (same fields) |
| `pg` | `Protocol` | `ProtocolViolation` |
| `pg` | `Dns` | `NoHost` |
| `pg` | `Tls` | `TlsNotOffered` (the server refused TLS), `HandshakeFailed` |
| `pg` | `BadUrl` | `MalformedUrl`, `PasswordInUrl` |
| `pg` | `BadArg` | `ArgTypeMismatch` |
| `session` | `Bad` | `Malformed`, `TagMismatch`, `UnknownVersion` |
| `strings` | `BadUtf8` | `MalformedUtf8` |
| `time` | `Bad` | `Malformed{pos}`, `FieldOutOfRange` |
| `tls` (`Parse`, `Load`) | `crypto.pem.Bad` (no such block) | `MissingCertificate`, `MissingKey` |
| `tls` (`ParseRoots`) | `BadRoots` | `MissingCertificate`, `MalformedCertificate{index}`; PEM errors keep their `crypto.pem` labels |
| `utf8` (an index given to `Str`) | `strings.BadUtf8` | `NotCharBoundary{pos}` |

### Language

- Marking a named function type `@scoped` lets its values capture a `task.Domain` (for example `@scoped type Handler func(r Request) Response`). The standard library marks `http.server.Handler`, `Before` and `After`, so a route handler can capture a connection pool held in a domain. A lambda of any other function type that captures a domain is rejected where the capture is written
- Where a value that holds a domain may go is decided by how long the place lives, not by its type. A value that captures a domain cannot be stored in a place that outlives the scope that made the domain: a channel made outside that scope, the state of a domain of an outer scope, a place reached through a `mut` parameter (checked at the call), or the result of that scope. Inside the scope it can be sent on a channel, put in the state of another domain of the same scope, and passed to a child task. A `@scoped` value that captures nothing is not limited at all
- A function can return a domain it received as an argument, and a value that captured such a domain; the caller's scope outlives the call. A generic function that only returns its type argument or puts it in a recursive type accepts a type that holds a domain
- Explicit type arguments of a call accept every type that can be written in a type position, and more than one of them: `f[[]T](x)`, `f[map[string]int](x)`, `f[T?](x)`, `f[A, B](a, b)`. Before, only a single type name was accepted
- The elements of a slice literal, and the keys and values of a map literal, can leave out the struct type name (`[]Route{{method: "GET", path: "/"}}`). This also works for nested literals and for element types `T?` and generic types. An element type that is not a struct still needs the name, and so do struct fields, arguments and return values
- A pipeline stage takes explicit type arguments and `?`. `x |> f[T](a)` is `f[T](x, a)`, and `x |> f(a)?` is `f(x, a)?`

### Added

- `http.server.Serve` runs a whole server from a list of listeners and a route table. One call serves several ports (plain, TLS, HTTP/2), and if one port fails it stops the others. The reasons a port cannot be opened are `net.AddrInUse`, `http.server.ListenDenied`, `http.server.ListenFailed` and `net.MalformedAddr`. After the ports are open, it returns `http.server.AcceptFailed` when it can no longer accept connections, and `io.Expired` when the deadline of the enclosing `task.Run` passes. `ready:` runs once, after every port is open. Passing `ServeConn` to `net.Serve` or `tls.Serve` also works
- `maxBody` of `http.server.Route` is a body limit for the requests of that row only. It wins over `maxBody:` of `ServeConn`. A request that matches no row is checked against `maxBody:` of `ServeConn`
- `drain:` and `stop:` of `net.Serve` and `tls.Serve`. `drain:` is the longest time to wait for requests in progress (8 seconds when omitted, 0 to not wait). `stop:` is a function that starts the shutdown when it returns. A Serve stopped by `stop:` returns nil, so the program can clean up
- `os.Terminated()` waits until SIGTERM or SIGINT arrives. `stop: os.Terminated` stops the server on a signal and then runs the rest of the program
- `json.Merged[A, B]` writes the fields of two structs into one JSON object, so a response that adds a field to an existing struct no longer needs a type that repeats every field. `json.Decode` reads it back. A field name shared by A and B is a compile-time error
- `json.Decode[[]Item](d, n)` and `json.Encode[[]Item](xs)` read and write a JSON array at the root. `json.Encode(xs)` also infers the type argument from a slice
- `compress/zlib`: `Encode`, `EncodeWith` and `Decode` for zlib (RFC 1950), the body format of HTTP `Content-Encoding: deflate`
- `handler:` of `http.server.NewTable` receives every request that matches no row, so the built-in 404 and 405 answers are not sent when it is given. The rows may be left out (`NewTable(handler: route)`)
- `http.server.WithHeader(r, name, value)` returns the response with one more header
- `pg.SplitUrl(u, policy:)` splits a URL with a password into a URL without it and a `Policy` that holds it. `TwoPasswords` is returned when both the URL and `policy:` have a password
- `http.UnsupportedMediaType` (415)

### Changed

- On SIGTERM and SIGINT a server now answers the requests in progress before it stops. Before, it ended at once. When the first signal arrives while `net.Serve`, `tls.Serve` or `http.server.Serve` is running, the listeners are closed, requests in progress are answered, and connections that are only waiting for a request are closed. When that is done, or when the `drain:` time has passed, the process ends the same way as the signal's default action (exit code 143 or 130 as PID 1). HTTP/1.1 responses written in the meantime carry `Connection: close`, and HTTP/2 connections get a GOAWAY frame. A second signal ends the process at once. Programs that use neither Serve nor `os.Terminated` behave as before
- The headers of a response with a `stream` are sent by the time the `stream` function first waits or finishes. Before, they were sent before `stream` ran. The headers arrive later when a `stream` computes for a long time without waiting
- When a connection task of `net.Serve` is cut at the memory ceiling, one line on standard error gives the ceiling, the amount in use and a suggested `budget:` (at most one line per 10 seconds for each pool)
- The limit on the number of error labels, the standard library's included, is now 254 instead of 126, and a program past it gets an error that names the count and the limit. Before, a program that declared many error types was rejected with an error at a line of the standard library
- `sober check --core-json` writes each large type once, in a leading `"tys"` array, and refers to it as `{"k":"tref","i":n}` where it is used. Tools that read this output must expand the references; every reference points to an earlier entry of the array
- The trust store used to verify certificates is updated to NSS 3.135

### Performance

The profile numbers are from HttpArena profiles run on our own machine (the server on 8 cores with 16 hardware threads, the load generator on the other 8 cores), compared with v0.7.12. They are medians of repeated runs, and only differences larger than the variation between runs of one version are listed. Instructions and cycles are per request.

- json (4,096 connections): about 63% more requests per second, with about 38% fewer instructions. This comes from building an append to a slice returned by a function directly in the caller's destination, and from faster reading and writing in `std/json`. We did not measure the share of each
- json-h2c: about 20% fewer instructions. It serves about 7% more requests per second at 1,024 connections and 5% more at 4,096. Peak memory is about 14% lower at 1,024 connections and 21% lower at 4,096
- json-comp (4,096 and 16,384 connections): about 4% more requests per second, with about 4% fewer instructions
- json-tls: about 12% fewer instructions. The difference in requests per second is within the variation between runs
- static-h2: about 7% fewer instructions and 10% fewer cycles. With the server limited to 4 cores (8 hardware threads), so that its CPU is the limit, it serves about 4% more requests per second
- async (32,000 connections): about 1.6% fewer instructions and 5% fewer cycles
- Slower: async-db (1,024 connections) takes about 8% more cycles and 1% more instructions, its peak memory is about 9 to 10% higher (about 17 MB), and it serves about 4 to 5% fewer requests per second (measured on the same day as v0.7.12). The benchmark server now answers `/async-db` from a handler in the route table, which copies the body more often. It does not come from a change in the standard library or the compiler (see "Known")
- Slower: the peak memory of baseline-h2c is about 3% higher at 256 connections, 7% at 1,024 and 11% at 4,096. The cause is not known yet. With the server's CPU as the limit (1,024 connections, one build) it takes about 2% more cycles than the earlier record and about 1.2% more than v0.7.12 measured on the same day. In the setup measured with 8 builds it takes about 1.5% fewer
- `sober check` is faster on programs that use `http.server`. Compared with v0.7.12, it runs about 24% fewer instructions on `examples/web_server_h2.sober` (each version with its own copy of the example). `sober build` runs about 4% more instructions on the same example; three runs of one version differ by about 3%, so the increase is small. When a program passes function values, each parallel part of the check repeated the same computation over the whole program. It now runs once

### Fixed: security and safety

About versions: "reproduced" means the program was run with that version's compiler. "Present since" is decided from the date of the commit that introduced the code; that version itself was not run.

- `sober build`, `run` and `test` accepted a channel whose payload type holds a mut slice or mut map (`task.NewChannel[Box](1)` with `type Box struct { v mut []int }`). Sending does not copy those contents, so a write after the send was visible to the receiver, and two tasks could write the same value at the same time. It is now rejected. `freeze` the value before sending it, and write the payload type without `mut`. `sober check` already rejected it, with an unclear message; both now give the same one. Since v0.5.0; reproduced on v0.7.12
- `sober build`, `run` and `test` accepted a body of `task.Read`, or a `when:` of `task.Await`, that writes a mut slice in the state of a domain. When it wrote a string made there, the state pointed to freed memory after the body ended, and the next read showed the contents of other values. A `task.Update` body that called a function which takes the state and writes it did the same. When the state holds mut slices or maps inside other values (`[]mut []string`, for example), writes through a `clone`, a function result or a pipe had the same effect. Writes from Read and `when:` are now rejected whatever the type of the value, and so is passing the state from a Read body to a function whose parameter holds a mut slice or map inside, even if that function only reads; write in `task.Update`. `sober check` already rejected the direct form. Since v0.7.1. Reproduced with v0.7.12
- `sober check` and `sober build` both accepted a direct `append` to a mut slice of the state of a domain in the body of `task.Read`, `task.Update` or `task.Await`. At run time the program accessed address 0 and stopped with `invalid memory access`. It is now rejected. Reproduced with v0.7.12
  - Rejected: `y := append(st.items, v)`
  - Accepted: `y := append(clone(st.items), v)` (it grows a copy; the state does not change)
- `sober build`, `run` and `test` accepted values that must not cross a task boundary when they were wrapped in 8 or more levels of structs: a child task capturing a mut value or a handle, a child task whose result holds a mut value, a domain leaving its scope, and others. Some forms inside a union or a map were accepted even at one level. They are now rejected however they are wrapped. `sober check` already rejected them. Reproduced on v0.7.12
- A field of another package's struct cannot be read from outside when it holds mutable contents. When those contents were wrapped in 8 or more levels of structs, `sober check` and `sober build` both accepted the read, and two values could end up sharing the same contents. It is now rejected at any depth. Since v0.6.0; reproduced on v0.7.12
- `sober check` missed a `@secret` value reaching a branch condition or an index after the value was bound to another name five or more times in a row (`a := key`, `b := a`, …). It is now rejected however many times it is bound. A chain with a computation in between was already rejected. Since v0.6.1; reproduced on v0.7.11 and v0.7.12
- When an error value moved through 17 or more variables in a loop, `sober check` missed its label and accepted a `switch` that did not cover it. At run time the program died with `panic: unreachable code reached`. Since v0.5.0; reproduced on v0.7.12
- A zero `session.Key{}` used an empty HMAC key, so on a server that forgot to set its key anyone could forge a token that `session.Open` accepted. A zero key can no longer be written outside the package. Present since v0.7.0
- `u, _ := session.Open(…)`, with the error ignored, produced a value that passed `session.Check` and that `Who` reported as an authenticated empty subject. `u` is now nil when `Open` fails. Present since v0.7.0
- A `crypto.aesgcm.Key` not made by `Prepare` read memory outside the key and returned wrong ciphertext that could expose plaintext blocks. Such a key can no longer be written outside the package. Present since v0.6.0
- `crypto.sha256.State`, `task.Local`, `pool.Scratch` and `pg.Row` could be built outside their packages with field literals. A forged value read or wrote memory out of range, or turned unchecked bytes into a `string`. Forged values can no longer be built. Present since v0.7.1 for `pg.Row` and v0.6.0 for the others
- An `http.server.Out` written by hand with an out-of-range slot made the HTTP/2 send path write outside the connection's record. The send now returns `io.Expired`. Present since v0.7.9
- The value of a failed `task.Await` could be another value of the same function instead of the zero value. When the result type held a `string?`, the program could read an arbitrary address and crash. Present since v0.7.1; reproduced with v0.7.12
- A program accepted by `sober build` could carry a domain out of its scope and use it after the scope closed, which could make the program hang. Reproduced with v0.7.11 and v0.7.12; v0.7.1, where domains were added, to v0.7.10 were not checked
- A program accepted by `sober build` could wait inside the body of a domain call. Two tasks holding two domains in opposite orders, for example, could leave the program stuck. Reproduced with v0.7.12; earlier versions were not checked

### Fixed: server

- An HTTP/2 request over the body limit gets 413 at once. When a client that kept to the flow-control window sent a body over the limit, no response came and that stream stalled. Other streams on the connection were not affected. Reproduced on v0.7.12
- With `conns:` given to `net.Serve`, an HTTP/2 stream that waits could be cut while it built a response larger than its `budget:` (the client saw RST_STREAM with INTERNAL_ERROR)
- After a child task died at the memory limit, its parent task could die too at its next small allocation. This happened when the child could not reserve its memory and ran on top of the parent. With HTTP/2, one cut stream could close the connection and lose the answers of the other streams. A dead child's memory no longer stays in the parent's usage. Reproduced with v0.7.12
- On the path that does not use io_uring, `net.Serve` could refuse new connections before reaching the number given to `conns:`
- An HTTP/2 connection could leave a request unanswered when memory was short and the peer kept cancelling streams that were still waiting to start. Only that connection was affected. Present since v0.7.7
- The route table could pick a less specific route, depending on the order of the table, when a path segment of the request started with `:` or `*` and the whole path was equal to the text of one route's pattern. The rule is now the same for every request: static > `:name` > `*name` at the first segment where the patterns differ, and the earlier route only for equally specific patterns. Present since v0.6.0
- When the number of workers times the number of listeners was above 256, the listeners past 256 were missing from `net.Waiting` and from the computed backlog size
- When several `net.Serve` calls started together, the memory-limit diagnostic could name a smallest limit that was too small
- Calling `net.Pair` repeatedly could lose the server side's response. With two or more workers, a closed fd was closed again when the task ended. `net.Serve` over real TCP is not affected. Reproduced with v0.7.12

### Fixed: compiler and tools

- `sober check` crashed on a program whose `task.Spawn` body has about 980 or more statements: it reached the limit on region depth (exit code 102). `sober build` accepted it. The check now works on a body of 3,000 statements. Reproduced with v0.7.12
- A shared build cache could produce a wrong executable (wrong values or a crash) in two cases: building a package that uses values of a named function type after another program whose captured values have a different shape, and rebuilding after adding, retyping or reordering the fields of a struct that a function value captures. Reproduced with v0.7.12
- Saving a file while `sober build`, `run`, `test` or `check` ran could make a later command return the result for the old contents. Adding a `.sober` file to a package directory while a command ran had the same effect. Also present in v0.7.12
- `sober watch` could print the stale result of a round that started in the middle of a save, and could print the previous error at a position in the new source. A file rewritten after the check now gets "changed during the check" instead of a position, and `sober fix` does not write fixes into such a file. Also present in v0.7.12
- Using `sober check` and `sober build` in turn could make the cache drop each other's results, so everything was redone with no change
- When a function that returns a slice failed with `?` in the same loop after appending to the result, the partial value stayed in the caller's region, and memory grew with every failure
- Writing a lambda in a branch of an if expression whose condition is `p == nil` or `p != nil`, as a value of a named function type, stopped `check` and `build` with an internal error. Reproduced with v0.7.11 and v0.7.12
- `sober check` now accepts these forms, which `sober build` already accepted:
  - reading a field of a value bound by a multi-value binding of a generic function called with explicit type arguments (`tx, rx := task.NewChannel[T](…)`)
  - reading a struct field of an element taken from a nested slice or map (`g[0][0].x` for `g := [][]P{…}`)
  - a lambda given to `task.Spawn` that captures the variable of a `for` over a slice (`for l <- ls { task.Spawn(s, () => l.name) }`)
  - a lambda passed for a function type with a `mut` parameter whose type has a field that is a struct with no fields
  - a lambda kept as a value whose body returns a captured slice or string as is, or puts it directly in a struct or a union (`(x) => R{a: x, b: b}`). Reproduced with v0.7.12
  - passing a domain from inside a scope together with a `mut` argument from outside it
  - waiting with `task.Await` on a state that holds a mut slice or a mut map (`task.Domain[Buf]` with `type Buf struct { b mut []int }`). The error used to point at a line of `std/task`. Reproduced with v0.7.12
  - reading a struct field of a slice element directly from the result of `append` (`xs[0].n` for `xs := append(a, x)`). The same holds when the slice comes from a nested function result, a struct field, a multi-value result, the result of a generic function, or the variable of a `for`. Reproduced with v0.7.12
- Passing a body with no value (for example a lambda that ends with an assignment or `println`) to `task.Run`, `task.Spawn`, `task.Update` or a generic function was rejected with an internal error. The message now says that the body needs a value and how to write it. Such a body is still rejected. Reproduced with v0.7.12
- Iterating over the slice a function returned counted the elements as secret only because an argument of the call was secret

### Known

- `sober check` (not `sober build`) rejects these five shapes, which are correct and run correctly after `sober build`. A fix is planned for 0.7.14
  - Inside a child task, a recursive function or a call through a function value returns or receives a handler that holds a domain
  - A recursive function is given two domains made in different scopes
  - Inside a child task, a function is passed a domain whose state holds another domain
  - A `@scoped` value that captures nothing is appended to a mutable slice that may hold domains. Calling a helper that registers handlers inside `task.Run` is one case
  - Inside an expanded function with a `mut` parameter, a recursive call is passed a mutable struct that holds a `@scoped` value
- Any of these avoids the five shapes above
  - Write the recursion as a loop
  - Call a named function instead of a function value
  - Write the body directly inside the child task
- `sober check` rejects a type pattern in a `switch` over two or more values (`switch s, n { case Rect{w, h}, _: … }`). `sober build` accepts it and the program runs correctly. Nesting switches over one value avoids it. A fix is planned for 0.7.14
- A mut slice in the state of a domain cannot be grown by a direct `append` in the body of `task.Read`, `task.Update` or `task.Await`. Write `append(clone(st.items), v)`. `clone` copies one level, so to grow an inner slice write `append(clone(st.grid[0]), v)`. Such programs used to stop at run time (see "Fixed: security and safety")
- The body of `task.Read` and a `when:` cannot pass the state to a function whose parameter holds a mut slice or map inside, even if the function only reads. Write the code in the body, or pass only the values it needs. When the state type belongs to another package, a field with mutable contents cannot be read from outside, so write the body inside that package. `sober check` rejects this in v0.7.12 too
- The bodies of `task.Update` and `task.Await` cannot bind a copy of the state with `mut` (`mut y := clone(st.items)`). Both `sober check` and `sober build` reject it, whatever is written afterwards. For a slice of strings, writing an element of a copy bound without `mut` is rejected too. Same in v0.7.12
  - Accepted: bind the grown result to a new name, as in `y := append(clone(st.items), v)`
  - In the body of `task.Read` and in `when:`, `mut y := clone(st.items)` is accepted, and so are writing its elements and growing it with `append`. The error for writing the state there suggests this form
- A generic function whose body sends a value of its type argument on a channel, hands it to a child task or puts it in a domain's state rejects a `@scoped` type as the type argument, even when the value captures nothing (both `sober check` and `sober build`). Sending the same value without the generic function is accepted. A fix is planned for 0.7.14
- The body returned by a handler in the route table may be copied two extra times before it is sent. The response is the same, but a large body costs that much more work and memory. Same in v0.7.12. A fix is planned for a later version
  - Form we checked: `handler: items` names a function that returns `http.server.Json(json.Encode(…))`. In a small example with a body of about 8 KB, it runs about 23% more instructions per request. Wrapping it in a lambda, `handler: (r) => items(r)`, avoids the extra copies in this example
  - Some forms copy more even inside a lambda. `/async-db` of the benchmark server, which calls a function that builds the body inside `pg.With`, is one
- `http.server.Serve` always contains the TLS and HTTP/2 code. We plan to reduce this in 0.7.14
  - Executable: a program rewritten from `net.Serve` and `ServeConn` gets about 0.7 MB larger (66 to 70% in the examples)
  - Work done by `sober build`: after rewriting to `Serve`, 34 to 40% more on the first build and after each edit. Peak memory grows by about 38%
  - Programs that do not call `Serve`: a program that uses `std/http/server` also does more work on the first run and after each edit (in a small example, 25% more for `sober check` and 10% more for `sober build`)
  - What does not grow: repeating a run without a change, and the memory of waiting connections in a running server. A waiting plain-text HTTP/2 connection takes about 4.3 KB less
- Appending two or more pieces to a string with `+` in a loop, as in `s = s + x + ","`, uses memory that grows with the square of the number of iterations. Joining 10,000 items of 10 bytes takes about 540 MB, and 40,000 items stop with `RegionExceeded`. Split it into `s = s + x` and `s = s + ","`, or write `s = "${s}${x},"` (about 10 MB for 40,000 items). Same in v0.7.12. A fix is planned for 0.7.14
- Deep nesting or a very long chain stops the compiler with `panic: RegionExceeded{cause: depth_limit, …}` and no source position. v0.7.12 does the same. These sizes were measured on small programs; combined with other shapes the limit comes sooner
  - A chain of `else if`: about 200
  - A chain of `+` or `&&`: about 330 terms. For `&&`, about 250 with `sober build`
  - Nested calls `f(f(…))`: about 80 levels
  - Nested parentheses: about 100 levels
  - Nested blocks (an `if` inside an `if`, and so on): about 57 levels
  - Nested struct literals: about 70 levels
- To avoid it, split the chain with intermediate variables or move part of the body into a function. A chain of `else if` can also be written as a `switch`

## v0.7.12 (2026-12-14)

A fix and performance release, mostly for HTTP/2. One standard-library change needs a code change: `http.server.Dispatch` now takes an `http.server.Table` built once with `http.server.NewTable`, not a `[]http.server.Route`.

### Changed

- `http.server.Dispatch(t Table, r Request)` takes a route table. Build it once, when the server starts, with `t := http.server.NewTable(routes)` and pass `t` to `Dispatch`; passing a `[]http.server.Route` is now a type error. Matching rules are unchanged: routes without parameters are looked up by method and path, the others are tried in order as before. The table is a copy: changing the `[]Route` after `NewTable` does not change it
- HTTP/2: the concurrent-stream limit now counts the streams that are open from the peer's point of view (RFC 9113 section 5.1.2). A stream the peer cancelled with RST_STREAM no longer counts against the limit, though its slot is reused only after its handler finishes. A stream opened above the limit is refused with REFUSED_STREAM, and these refusals now draw on the same budget as RST_STREAM (1,000, refilled at about 20 per 0.54 s); a peer that exhausts it gets GOAWAY with ENHANCE_YOUR_CALM. Refusals because the server is out of stream slots (128) are not counted

### Performance

Numbers are from HttpArena profiles run on our own machine (the server on 8 cores with 16 hardware threads, the load generator on the other 8 cores), compared with v0.7.11: the median of 8 builds with different code layouts. Where the load generator, not the server, is the limit, requests per second say little, so for HTTP/2 we also give the numbers with the server limited to 4 cores (8 hardware threads) and the load generator on the other 8 cores, so that the server's CPU is the limit.

- Plaintext HTTP/2 (h2c) sends the frames of one round with a single gather send (sendmsg). json-h2c serves about 181% more requests per second at 1,024 connections and 231% more at 4,096 (157% more with the server's CPU as the limit), and its peak memory at 4,096 connections is about 54% lower
- Tasks run sequentially by default: a child runs on its parent until it first waits
- HTTP/2 request headers: header blocks decoded before on the connection are reused from a cache with up to 32 entries, so clients that rotate between URLs hit it too, and frame headers are written a word at a time. With the server's CPU as the limit, baseline-h2c serves about 17% more requests per second and baseline-h2 about 20% more; both run 15% to 19% fewer instructions per request
- HTTP/2 static files run about 9% to 11% fewer instructions per request (static-h2 serves 3.8% to 4.6% more requests per second; 1.8% more with the server's CPU as the limit), and clients that rotate between 20 URLs keep about 3.4 KB less memory per connection
- Routing with `http.server.Table` looks up routes without parameters by method and path instead of scanning the list. A route with parameters is still found by scanning, after the lookup misses
- latency-1m: the 99th percentile latency at a fixed 1M requests per second is about 41% lower
- A slice grown in alternation with more than about 48 others no longer makes growth quadratic: the per-worker growth cache holds 4,096 entries instead of 64 (about 160 KB per worker). Appending in bulk to a slice that is not at the end of its region is no longer quadratic either
- The TLS handshake no longer leaves an extra copy of its buffers on the connection; a TLS connection held idle uses about 2.4% less memory (connections-1m-tls)
- Known: json-tls uses about 6 KB more peak memory per connection than v0.7.11 (8.6% at 4,096 connections), and baseline-h2c at 1,024 connections serves about 1.7% fewer requests per second when the load generator is the limit (the cause is not yet identified), although the server runs 19% fewer instructions per request

### Fixed

- A connection task that kept many values live across a wait could see them overwritten after the wait (wrong output, or a child dying at the region depth limit). The register save area of a shallow sleep, where a waiting task drops the stack frames below its body, was fixed at 5 words, and a 6th value shared a slot with something else. The save area is now sized for the largest wait point. Present since v0.7.2
- A task started with `task.Spawn` whose body calls a function that does not return could put its values in the parent's region, then crash with a null reference or silently share memory with the parent's later allocations. The leaf-region optimization no longer applies at a task's entry. Present since v0.7.2 at least
- Loops that copy or fill slices, compiled into one bulk operation, could overflow when computing the count or the bounds check with limits or indices near the minimum or maximum integer: a loop that should not run at all ran without end, and an access that should panic (exit 101) read or wrote out of range instead. The bulk form now compares before subtracting and behaves exactly as the loop. Present since v0.7.6 at least
- `print.Log` wrote negative integers with an absolute value below 10^8 zero-padded (`-1` as `-000000001`). They are now written as `json.Encode` writes them. Present since v0.7.6, which added `print.Log`
- HTTP/2: a client that stayed within the concurrent-stream limit could have new streams refused with REFUSED_STREAM. This happened when it cancelled a long-running handler with RST_STREAM and opened a new stream right away: the cancelled stream was counted until its handler finished. See Changed

## v0.7.11 (2026-12-10)

A performance and fix release, mostly for HTTP/2. One language change rejects string literals that were accepted before: a string literal must now decode to valid UTF-8. Linux 4.11 or later is now required.

### Language

- String literals accept the hex escape `\xHH` (exactly two hex digits, either case), for control characters, 0x7f, and UTF-8 sequences written byte by byte
- A string literal must decode to valid UTF-8, each constant part of an interpolated literal on its own. A literal that does not, such as one holding a raw byte 0xff or `"\xff"`, is now rejected with a diagnostic at the offending position; v0.7.10 accepted it. Write arbitrary bytes as a `[]byte`. A malformed escape (`\x` with fewer than two hex digits, or an unknown escape) is also rejected at its position
- `sober fmt` keeps a literal that contains `\x` as written

### Platform

- Linux 4.11 or later is required. `io.Stat` now uses `statx` and returns `io.Other` on kernels without it (the static file cache of `http.server.Static` already used `statx`). Only kernels used in development and CI are tested; 4.11 itself has not been tried

### Performance

Numbers are requests per second on HttpArena profiles run on our own machine, compared with v0.7.10 (median of 8 runs with different code layouts).

- HTTP/2 response headers are encoded with the HPACK dynamic table, and an undecorated response is encoded once by the connection instead of by each stream. A request header block identical to the previous one on the connection, and a Huffman-coded string decoded before, are not decoded again. Plaintext HTTP/2 (h2c) serves about 8% to 29% more requests per second on baseline-h2c, and HTTP/2 over TLS about 51% to 92% more on baseline-h2. With 4,096 connections the per-connection encoder table no longer fits in cache, and json-h2c is about 1.4% slower than v0.7.10 there (no change at 1,024 connections)
- HTTP/2 static files: a stream hands its last body range to the connection and ends without waiting for the peer to read it, and a stream can queue a whole cached body in one step. Over TLS, a connection whose send round is full leaves the remaining streams to the next round. Static files over HTTP/2 + TLS serve about 38% to 43% more requests per second (static-h2)
- JSON: formatting floats no longer grows two lists in the same region in turn, and integers take a shorter path. json-comp serves about 4% to 5% more requests per second, and async-db runs about 9.6% fewer instructions per request
- `compress/flate` and `compress/gzip` at level 6 (the default, also used by `http.server.Gzip{}`) no longer insert the last two positions of a long match into the hash chains. Compression runs about 3.4% fewer instructions on json-comp. The output differs from v0.7.10: 1 to 3 bytes larger on the JSON responses measured, and up to about 6% larger on synthetic inputs with short random repeats
- Smaller reductions in per-request work: routing compares the static part of a route pattern 8 bytes at a time, HTTP/2 checks the space in its send buffer once per frame, TLS on the epoll path no longer seals the same plaintext twice, and copies of 33 to 64 bytes use two 32-byte moves
- Building a function with a very large body uses much less memory (2.67 GB less on a function of 1.26 million instructions); the generated code is unchanged

### Fixed

- `http.server.ServeConn` now shuts down the sending side and reads the rest of the request stream before closing a plaintext connection on every path that decides to close it (`Connection: close`, the HTTP/1.0 default, and error responses). Data that arrived after the decision could turn the close into a reset, and the client then lost the response it had already been sent. Before, only error responses did this. `ServeConn` now returns after the peer's FIN, 64 KiB, or about 2 seconds; a loop that calls `net.Accept` and `ServeConn` in turn does not accept the next connection during that time. A program that runs the client in the same task as the server, and closes the client only after `ServeConn` returns, now waits about 2 seconds
- TLS connections could corrupt memory of another task and crash the server (`invalid memory access`) under load. A connection whose received data ended in the middle of a TLS record kept the rest in a buffer allocated at a region that was released when the handshake returned; later copies into it overwrote whatever reused that memory. Seen with fast TLS POST requests. Present in v0.7.10
- A response on an HTTP/2 over TLS connection could stall until the peer closed the connection (seen as one timeout per h2spec run, present since v0.7.8 at least). A child task started lazily that returned without allocating made the runtime release memory pages that belonged to other tasks, and the connection lost the child's signal
- `sober check` rejected a program that passes a local `mut` value created inside a block or loop, together with an outer `mut`, to a function that is expanded inline and passes them on to a function that is not (for example a recursive one); `build` was correct. Such programs are now accepted
- The build stopped with an internal error (`lower.InvalidIR`) on a function that reads a map at its start and writes the same key in a later block, such as `q := m[k]` followed by `if q == nil { m[k] = x }` on a `mut` map parameter (present since v0.7.8 at least). The map-lookup fusion merged the first lookup into the later one, which cannot dominate the function's first block. `check` and `--no-opt` were not affected; the workaround was to build that program with `--no-opt`. The fusion now only merges a later lookup into an earlier one that dominates it
- A child task that failed admission (its estimate did not fit the ceiling) runs on its parent instead. Such a child could die with `RegionExceeded{cause: budget}` while it stayed inside the ceiling: its estimate stayed reserved in the pool's accounting while its allocations were also counted in the parent's, so the ceiling check counted it twice. The check now uses what is actually allocated. When such a child does die, it is now also counted in `died` of the pool in `task.Ledger()` (it was already counted in `cut`)

## v0.7.10 (2026-12-06)

A fix release. A server again holds more than about 65,536 connections. No language or API changes.

### Performance

- HTTP/2 over TLS no longer zero-fills each response body one byte at a time before copying it into the record (the zero-fill took about 2.5% of the cycles of static files over HTTP/2 + TLS)

### Fixed

- `net.Serve` / `tls.Serve` refused every new connection beyond about 65,536 live connections, even with plenty of memory left (introduced in v0.7.9). The process-wide ceiling also counts tasks, as a bound on the address space that task slots take, and v0.7.9 started closing a connection whenever this count overflowed. Connection tasks use small slots and hold none while they wait, so the count is not a bound for them: a connection is now admitted when only the task count overflows, as in v0.7.8. Running out of memory still closes new connections, and the address space is still bounded by the slots actually mapped (connections are refused past 96 TiB). Seen on the HttpArena connections-1m profile: v0.7.9 held 1,024 of 1,000,000 connections and closed connections 6.6 million times in one 10-second window

## v0.7.9 (2026-12-05)

A release about memory discipline and code generation. A server now stays inside its memory ceiling under hostile load: it refuses new work instead of being killed by the kernel. A new register allocator speeds up compute-heavy code, and HTTP/2 static files are served from memory. It includes incompatible changes.

### Breaking changes

- Incompatible: a standard library function given an argument outside its range now panics with `arg.OutOfRange{name, value, lo, hi}` (the new package `std/arg`). Out-of-range values are the caller's bug, like an out-of-bounds index; values that come from outside must be brought into range before the call. These labels are replaced by `arg.OutOfRange`: `flate.BadLevel` (also raised by `gzip.Encode`) and `http.server.BadLevel` (level 0 to 9), `rand.NonPositiveBound` (`rand.Intn` and `crypto.RandIntn`, n from 1 to 2^62), `binary.OutOfRange` (`Load64`, `MatchLen`, `AppendWord`), `quick.BadRange` (`Int`, `Pick`, and the `max` of `Bytes` / `String` / `Runes` / `Slice`; an empty list given to `Elem` keeps `quick.BadRange`), and `pool.BadScratch`. Migration: switch on `arg.OutOfRange` instead of the removed labels
- Incompatible: arguments that were silently clamped now panic with `arg.OutOfRange` when out of range: `region:` of `net.Serve` / `tls.Serve` (1 MiB to 512 MiB), `backlog:` of `net.Serve` (1 to 255), `maxBody` of `http.client` (0 to 1 GiB), and `maxRow` of `pg` (1 to 1 GiB)
- Incompatible: only nil means "the default". Values of 0 or below that used to mean the default are now out of range: `timeout` of `http.client` and `pg` (1 ns to 2^62 ns), `redirects` of `http.client` (0 or more; 0 means do not follow), and a `maxRow` of 0 for `pg`
- Incompatible: the named function type `tls.Handler` is removed. The third argument of `tls.Serve` is `func(c net.Conn) error?`. Code that passes a function or a lambda keeps working; code that names the type `tls.Handler` must write the function type instead. Pass a lambda that calls `http.server.ServeConn` directly (`tls.Serve(addr, cfg, (c) => http.server.ServeConn(c, route))`): a TLS connection waiting for its next request then sleeps without holding a stack, as a plain connection does
- Incompatible: `streamChunks` and `streamChunksPeak` are removed from `task.Ledger()`. The amount of HTTP/2 stream buffer in use is now `http.server.Ledger().streams` (`StreamView{used, peak}`), in bytes instead of 16 KiB chunks

### Memory

- A new connection that arrives while the memory ceiling of the process is full is closed at once instead of waiting (`reject:` is sent when given) and counted in the pool's `shed`. Admission now checks the process ceiling, not only the pool's. Before, a `net.Serve` with a large `conns:` could be killed by the kernel from outside connections alone (about 55,000 connections under a 512 MiB memory limit)
- Kernel buffers now count against the ceiling. A connection whose receive buffer is not being read (the io_uring receive ring ran out, or the connection reads with read(2)) counts the bound of its receive buffer (136 KiB); a connection that has sent more than 16 KiB not yet acknowledged counts the bound of its send buffer (`tcp_wmem` maximum + 64 KiB). When the bound does not fit, the connection is shut down and counted in `shed`
- `task.Ledger()` has two new fields, `rcvHeld` and `sndHeld`: the number of connections counted right now at the receive-buffer bound and at the send-buffer bound. A connection on the epoll path already counts the receive bound in its reservation, so `rcvHeld` counts only io_uring connections whose receive ring ran out
- A waiting connection keeps counting what it actually holds: the region it filled (a partly received request head, for example) and the page tables of its slot. Before, a connection that sent its head slowly counted 16 KiB while holding 40 to 58 KB, and 10,000 to 12,500 such connections got the process killed under a 512 MiB limit; 25,000 now stay inside it
- The accept loops of `net.Serve` declare a 16 KiB budget instead of the 1 MiB estimate (32 workers with 4 listeners: idle accounting about 340 MB -> 208 MB). When the accept loops of all Serves together would take more than 1/8 of the process ceiling, Serve prints the cause and the smallest memory limit that works on one line and exits with code 102
- A task that ends because an allocation did not fit the pool or the process ceiling (`RegionExceeded{cause: budget}`) is recorded as an input for determinism: whether it fits depends on when other tasks borrow and return. `task.Ledger().borrowOver` shows whether it happened. Ending at a region's own capacity (`slot_capacity`) does not depend on scheduling
- `SOBER_WORKERS` is now the maximum number of workers. Only worker 0 runs at start, and a worker is started when a child is queued and no worker is idle (`net.Serve` starts all of them before placement). A program that spawns no children creates no threads. The `task.Ledger()` fields keep the maximum

### HTTP

- `http.server.Static` keeps file contents in memory, up to the new named argument `memory:` per root (default 1/16 of the process ceiling, at most 64 MiB; 0 turns it off; 0 to 4 GiB). Every request checks the file with statx and serves from memory only when the file is the same (device, inode, size, modification time, ctime); otherwise it opens the file as before. The state is `http.server.Ledger().static` (`StaticView{cap, used, miss}`)
- Added `http.server.Ledger()` (`static` and `streams`)
- HTTP/2 sends bodies from the in-memory file records by reference instead of copying them
- A request body with Content-Length gets room for the whole body when the head arrives. Before, a body that arrived in small pieces was grown piece by piece; with 20 connections sending slowly, a 4 MiB body inside `maxBody` could exceed the connection's region and kill the connection. A body of unknown length (chunked, or HTTP/2 without content-length) is bounded by twice its final length
- `net.Serve` and `tls.Serve` close a connection gently: after the handler returns (for `tls.Serve`, after close_notify), they shut down the sending side, read and discard what the peer still sends until the peer closes, 64 KiB, or 2 seconds, and then close. Before, they closed at once; bytes from the peer that arrived after that (its close_notify, the next pipelined request) made the kernel reset the connection, and a peer that read slowly could lose the end of the last response

### Performance

- New register allocator (cycles, median of 9 layouts, v0.7.8 -> v0.7.9): revcomp -13.4%, knucleotide -2.7%, 1brc -1.8%, fannkuch -0.8%; nbody and mandelbrot unchanged
- HTTP/2 static files: 41 to 61% fewer cycles per request and 1.7 to 2.3 times the requests per second, with about half the peak memory (benchmark server, 16 workers on one CCD: cycles/request 349,136 -> 181,277, peak memory 1,807 MB -> 934 MB)
- JSON over TLS: -32% cycles per request (56,795 -> 38,556) and +8.6% requests per second. TLS Flush submits its send at once, and a TLS connection waiting for a request sleeps without holding a stack
- Other benchmark kinds (cycles per request, median of 8 layouts): 8gbit -7.1%, async -4.7%, json-comp -3.5%, json-h2c -3.4%. latency-1m (+2.0%) and pipelined (+1.1%) take slightly more cycles while running fewer instructions (-2.4% and -3.7%)
- Workers pinned to a CPU ask the kernel for a short scheduler slice (`SOBER_SLICE_NS`, default 100 µs, Linux 6.12 and later)

### Fixed

- `sober check` wrongly rejected a mut call inside a loop whose argument is built from an outer mut binding (`mut e := F{c: c}` then `step(mut e, i)`); `sober build` was not affected. A form that `check` still rejects (outer and inner mut values in one struct passed to a function that is not inlined) now comes with a line explaining why and how to rewrite it (examples/mutcell_neg_mixed.sober)
- `rand.Intn` and `crypto.RandIntn` never returned for n above 2^62. Such n is now `arg.OutOfRange`
- HTTP/2: a connection that left its receive loop on the send deadline (`sendWait:`) could stop for good while draining its streams (TLS h2 with 1,024 connections and 100 streams each)
- A worker could hang for good, at full CPU, when a child that did not fit the ceiling (and so ran on its parent's task) waited for io after any task had died. The connections on that worker never closed, and their share of the ceiling (`sndHeld`, for example) never came back. Found with HTTP/2 over the epoll path under a flood of clients that do not read; the io_uring path could hang the same way

## v0.7.8 (2026-11-30)

A performance release. No language or API changes. Fixes three HTTP/2 bugs.

### Performance

- Cut per-request CPU of the HTTP/2 server by 18% for small responses (A/B on the benchmark server: 7,462 -> 6,105 cycles/request). The work: workers now keep the slot of a child that returned without waiting and hand it to the next child; the runtime mux call was split into per-operation entry points, removing frame spills; dynamic-table entries in HPACK carry a "validated" flag so per-byte checks are skipped from the second use; the Huffman table is read directly instead of through hex decoding
- Raised JSON-over-HTTP/2 (h2c) throughput by about 38% and more than halved peak RSS (local measurement: 855K -> 1.18M requests/s; 590 -> 250 MB at 1,024 connections; 2,275 -> 979 MB at 4,096). The work: plaintext sends write into the connection send buffer by index; responses that add only Vary: Accept-Encoding take the fast header path; staging chunks come in six power-of-two sizes, each with a per-worker cache
- Shortened the TLS handshake by about 160 microseconds (benchmark server: ECDSA signing 509 -> 455 microseconds; x25519 Shared 53.5 -> 32.9 microseconds)
- TLS now ingests already-received request heads before computing the signature, bringing p99 down from 2.87 to 0.38 ms when heads arrive in bursts (benchmark server; -3 ms on JSON-over-TLS p99)
- Holding one million connections: a reworked timer wheel cuts idle CPU by 99% (18% under TLS), and dense placement of connection chunks cuts plaintext resident memory by 20% and page tables from 2.19 to 0.09 KB per connection
- Runtime: when taking another task's spare slot, the charged ceiling is carried over if the previous owner raised it by at most 64 KiB, reducing per-request instructions

### Fixed

- HTTP/2: in programs that call `http.server.ServeConn` directly on the main task (without `net.Serve`, as in-memory round-trip examples and tests do), values a handler built before waiting, and the request head, could be corrupted after the wait (introduced in v0.7.7). A child of another stream on the same connection took its region at the same address as the waiting child. Connections accepted through `net.Serve` were not affected
- HTTP/2: when the peer lowered the HPACK table ceiling below 4096 via SETTINGS, headers were encoded without sending a table size update. nghttp2-based clients (such as h2load with `--header-table-size`) failed every request with COMPRESSION_ERROR. A table size update is now sent at the head of every HEADERS block (RFC 7541 4.2)
- HTTP/2 + TLS: at the empty end of a stream with a declared length, truncation to the TLS per-record limit could go negative, writing a DATA header with a negative length; the peer would close the whole connection with FRAME_SIZE_ERROR

## v0.7.7 (2026-11-27)

This release rebuilds the performance of the HTTP/2 server. No language or API changes.

### Performance

- HTTP/2 server throughput is about 9.8 times v0.7.6 (local measurement: small h2c responses, h2load with 100 concurrent streams, 732K → 7.18M requests/s). The work: HPACK decoding in one pass (a 12-bit Huffman table, decoding straight into the receive buffer), cheaper response encoding (static-table indexing, batched copies), fewer copies of the request head (chunk ownership moves to the child, which gets a reference), lazy tasks for stream children (a child is promoted to a task only when it is about to wait; the semantics a handler sees and the fairness rules are unchanged), and same-round sending (the connection's task sends responses without waiting for the next receive round)
- TLS receiving decrypts straight into the caller's region, cutting instructions per request of a TLS echo by about 13%
- HTTP/1.1 is faster across the board (against Go on the same runner, baseline +3%, json +5%, and more over v0.7.6)
- Runtime: locked instructions per request cut to about a third (the SR_DEAD count is added only for children that died, the per-worker chunk cache ceiling went from 16 to 256, and a child's final signal is handed over directly)

### Fixed

- HTTP/2: in a specific ordering where a child dies right after posting its final signal, the death mark could stay on the slot and a later stream reusing the slot could be closed with RST_STREAM in error. The death mark's placement is fixed

## v0.7.6 (2026-11-24)

This release adds HTTP/2 to the HTTP server (h2c, and h2 over TLS picked by ALPN) and to the HTTP client, IPv6 to `std/net`, and structured logs (`print.Log`). A TLS connection is now a `net.Conn`, so the same functions read and write plain and TLS connections. `tls.Serve` also accepts TLS 1.2 when the Config asks for it (`tls.DangerouslyAllowTls12`); the default stays TLS 1.3 only. It includes incompatible changes.

### HTTP/2

- `http.server.ServeConn` answers HTTP/2 (h2c with prior knowledge, RFC 9113) when the new named argument `proto:` asks for it. `http.server.H1` (the default) is HTTP/1.1 only, as before. `http.server.H2` is HTTP/2 only: a connection that does not start with the HTTP/2 preface gets GOAWAY (PROTOCOL_ERROR). `http.server.Both` answers HTTP/2 when the connection starts with the preface and HTTP/1.1 otherwise. Each HTTP/2 stream runs the route on a task of its own, so a slow handler does not hold up the other streams of the connection. A peer that asks for more than 10,000 replies that are only control frames (SETTINGS and PING acknowledgements) between finished streams gets GOAWAY (ENHANCE_YOUR_CALM), counted in the pool's `shed`. So does a peer that makes the server send RST_STREAM faster than a budget allows (1,000 at once, refilled by 20 about every 0.54 seconds). So does a peer that sends two frames in a row that carry nothing (an empty DATA without END_STREAM, an empty CONTINUATION without END_HEADERS), or a header block longer than maxHead × 4 + 16 KiB. Under HTTP/2, `sendWait:` also closes a connection whose responses cannot be sent because the peer keeps the flow-control window shut. `ServeWith` gets `proto:` together with ALPN over TLS in a later change
- `http.client.Request`, `http.client.Stream` and `http.client.Open` also offer HTTP/2 (`h2`) by ALPN to https targets, and use HTTP/2 when the server picks it (one stream at a time per connection). The response shape and the rules for maxBody, redirects and sessions stay the same. A response whose body comes without content-length carries the header `transfer-encoding: chunked`. http targets stay on HTTP/1.1 only, as before
- `http.server.ServeConn` serves TLS connections. On a TLS connection the protocol is decided by ALPN and `proto:`, not by the preface (RFC 9113 3.2): `H2` speaks HTTP/2, `Both` speaks HTTP/2 when ALPN picked `h2` and HTTP/1.1 otherwise, and `H1` speaks HTTP/1.1. Responses to one received chunk are queued and sent together before the next receive
- Over HTTP/2, when a stream's child dies (route panics or exceeds its budget), the server sends RST_STREAM (INTERNAL_ERROR) for that stream and the connection goes on. Before, the stream never ended from the peer's side and the peer waited until its own timeout

### Breaking changes

- Incompatible: the route passed to `http.server.ServeConn` and the handler passed to `net.Serve` cannot capture a mut binding or mut contents, whatever `proto:` is. They run on tasks of their own (one per connection, and one per HTTP/2 stream), so writes from them race. Before, `sober check` rejected this with "core rule: spawn" at a line inside std/net, and `sober build` accepted it. Now both reject it at the handler. To migrate, keep the shared state in a `task.Domain`: make it with `task.NewDomain(s, init)` in the scope that calls `net.Serve`, capture the domain in the handler, and read and write it with `task.Read` and `task.Update` (examples/web_login.sober)
- Incompatible: `tls.Conn` and `tls.Recv` / `tls.Send` / `tls.Put` / `tls.Flush` are removed. The handler of `tls.Serve` (`tls.Handler`) is now `func(c net.Conn) error?`: the connection carries the TLS state, and `net.Recv` / `net.Send` / `net.Put` / `net.Flush` encrypt and decrypt on it, with the same rules as a plain connection. Migration: change the handler's parameter from `tls.Conn` to `net.Conn`, and replace `tls.Recv` / `tls.Send` / `tls.Put` / `tls.Flush` with `net.Recv` / `net.Send` / `net.Put` / `net.Flush`
- Incompatible: `tls.RecvMux`, `tls.ServeNet` and `tls.NetHandler`, added during this release cycle, are removed (`tls.Serve` with `tls.Handler` takes their place; `tls.RecvMux` took a type internal to std and could not be called outside std)
- Incompatible: the rule that breaking out of `tls.Recv` ends the reading of the connection is removed. After a `break`, the next `net.Recv` reads the rest, as on a plain connection
- Incompatible: errors on a TLS connection use the labels of `std/net`. A fatal alert from the peer and reading or sending after the connection closed return `io.Closed` (before: `tls.Closed`). A broken record (the server sends an alert and closes) returns `io.Other{errno: 71}` (EPROTO; before: `tls.BadRecord`). `tls.BadRecord` is removed. Migration: switch on the `io` labels
- Incompatible: `http.server.ServeWith` is removed. Migration: for a TLS connection, pass the connection that `tls.Serve` hands over to `http.server.ServeConn` (`tls.Serve(addr, cfg, (c) => http.server.ServeConn(c, route))`). For a round trip in memory (examples and tests), use `net.Pair` with `http.server.ServeConn` as the server

### TLS

- A TLS connection can send after the peer's close_notify (`net.Send` and `net.Put` on the connection that `tls.Serve` hands over). The peer's close_notify closes only the peer's write side; our write side is closed by the close_notify sent after the handler of `tls.Serve` returns (RFC 9846 6.1). Before, sending returned `tls.Closed`. A client that sends a request, closes its write side and then reads the response now gets the reply sent after `net.Recv` returns. Sending returns `io.Closed` only after a fatal alert was sent or received, and when the transport fails
- Added `tls.Protocol(c)`. It returns the protocol that ALPN picked on the connection (`"h2"`, `"http/1.1"`, or `""` when none was picked or the connection is plain)
- Added `tls.DangerouslyAllowTls12(cfg)`. A `tls.Serve` with this Config also accepts TLS 1.2 clients that do not offer TLS 1.3 (a client that offers 1.3 still gets 1.3; the default stays 1.3 only). Full handshakes only, with ECDHE-RSA and RSA key exchange over AES-128-GCM, ChaCha20-Poly1305 and AES-128-CBC (SHA-256 / SHA-1 MAC). ChaCha20 only on machines without AES-NI. A connection that ALPN settles on h2 uses ECDHE + AEAD only. The CBC path is constant time against Lucky13, RSA key exchange uses implicit rejection, and the server sets the downgrade sentinel and refuses renegotiation and TLS_FALLBACK_SCSV

### net and IPv6

- `net.Listen` and `net.Dial` accept IPv6 addresses in brackets: `[::1]:8080` and `[fe80::1%eth0]:8080` (the zone is an interface name or number). A listener on an IPv6 address sets IPV6_V6ONLY, so `[::]:8080` accepts only IPv6. An IPv6 address without brackets (`::1:80`) is `net.Bad`
- `net.Listen(":8080")` (the host left out) accepts both IPv4 and IPv6 on one listener (dual-stack: an IPv6 socket with IPV6_V6ONLY set to 0). On a kernel without IPv6 it listens on `0.0.0.0`. `0.0.0.0:8080` still accepts only IPv4, and `[::]:8080` only IPv6
- When a host name resolves to several addresses, `net.Dial` cuts each attempt except the last after 2 seconds and moves to the next address (the upper bound of the Connection Attempt Delay in RFC 8305 section 5). Before, an attempt to an address whose route drops packets waited until the scope deadline or the kernel gave up (127 seconds by default). The last attempt still waits until the scope deadline. DNS answers are tried with IPv6 and IPv4 alternating, IPv6 first (RFC 8305 section 4); /etc/hosts keeps the order of the file
- Name resolution for `net.Dial` asks for A and AAAA at once from one UDP socket and uses whichever answers arrive (NXDOMAIN on either side settles it; NODATA must come from both). IPv6 nameservers in /etc/resolv.conf and IPv6 lines in /etc/hosts are used. Before, only A was asked and IPv6 nameservers were skipped. Two answers that arrive together are no longer joined into one read, which could drop the second (the real answer after a spoofed one, for example)
- `http.client.Request` and `http.client.Stream` accept IPv6 addresses in URLs (`http://[::1]:8080/`). The Host header and the CONNECT authority keep the brackets, and redirects compare origins with IPv6 addresses in RFC 5952 form. A zone in the URL (`[fe80::1%25eth0]`, RFC 6874) is still `BadUrl`. `pg` connects to an IPv6 host in its URL (`postgres://u@[::1]:5432/d`)
- An IPv4 address with a leading zero in a group (`010.0.0.1`) is no longer read as an address. `net.Listen` returns `net.Bad`, and `net.Dial` looks it up as a host name. This closes the room for misreading it as octal, the same as Go 1.17 and later
- Added `net.Pair(server, client)`. It makes a connected pair of connections (a socketpair), runs `server` on one in a child task and `client` on the other in the caller, closes the client side when `client` returns and waits for `server`. The server's error value is absorbed and its death reaches the caller. Like the handler of `net.Serve`, `server` cannot capture a mut binding
- `conns:` of `net.Serve` / `tls.Serve` is now a ceiling on the number of connections. Children that a connection's task spawns (HTTP/2 streams, task.Spawn in a handler) are not counted. Before, they were, so once HTTP/2 connections reached `conns:`, no stream could start until a connection closed. The ceiling of a Serve with `conns:` is now `conns × 2 × (budget + task.Fixed())`: the second half is headroom for per-connection progress: the ceiling holds enough for every connection to run one child of its own at the same time, as large as the connection's reservation (the headroom is shared, not set aside per connection)

### Logs

- Added the package `std/print` with `print.Log(rec)`. It writes a record (a struct value) as one JSON Lines line, `{"ts":"<time>","<type name>":<fields>}`, to the log. The time is when print.Log was called (RFC 3339, UTC, milliseconds). The fields are written as by json.Encode, and a float NaN or ±Inf is written as `null`. print.Log returns nothing, never waits and never panics. Records go into a 64 KiB buffer per worker and are written out in batches. A record that does not fit in the buffer because the reader is behind, or one over 32 KiB, is thrown away without being written, and a `{"ts":…,"$dropped":{"n":N}}` line (N is the number thrown away) follows the records thrown away. The buffers are written out at normal exit, at a panic (before the panic message) and on SIGTERM and SIGINT (docs/guide/logs.md)
- The log goes to standard error. `@logs(stdout)`, written once before the package clause of a main package file, sends it to standard output. `sober check` rejects such a program when it prints results with `println`
- Added the effect `obs` (output that the program cannot read back). print.Log has it. An `@effects` declaration always allows `obs` unless it says `@effects(!obs)`, so print.Log can be called in an `@effects()` function, in the body and `when:` of a domain call, and in the function given to `cell.Update`
- `sober check` rejects a print.Log call whose record has a field that a `@secret` value reaches (nested struct fields and slice elements included). The diagnostic names the field as `Type.field` at the type declaration
- Added `logs` to `task.Ledger()`: `written` (records written out), `dropped` (records dropped) and `maxPending` (the most bytes waiting in a buffer; reading it resets it to 0). written + dropped equals the number of calls
- `print.Log`, `json.Encode` and `json.EncodeWith` take their type argument from the type of the argument: `print.Log(rec)`, `json.Encode(v)`. Writing the type argument (`json.Encode[T](v)`) is the same call. A generic function cannot pass a value of its type parameter to print.Log

### Language and compiler

- `sober build` / `run` / `test` reject a `task.Spawn` child that captures a region-backed value (string, slice, map, or a struct of them) made inside a loop iteration or a block, at the same point and with the same message as `sober check`. Before, the build path skipped this check and the child read freed memory at run time
- `sober check` warns at every call from outside std to a std function whose name starts with `Dangerously` (such as `tls.DangerouslyAllowTls12`), as it already does for `dangerously…` fields. There is no way to silence it
- `sober build --profile=<file>` places the code blocks that the profile marks cold after the hot code of each function. A profile is a text file (first line `sober-profile 1`) that scripts/profgen.sh writes from callgrind runs. Each line names a function by its key and the fingerprint of its code, and a line is used only when the fingerprint matches, so a line made by an older compiler or for older source changes nothing. The output depends only on the source, the compiler and the profile: the build cache and the replay of answers take the profile into the key. A file that cannot be read, or that is not a profile, stops the build with the reason. A profile none of whose lines matches prints a warning, and the build is the same as without it. The profile changes only the order in which the code is laid out, so it applies to the optimized executable and is read but not used for the other `--emit` forms
- `sober check` rejects a literal header name that std writes itself in `headers:` of the std/http/client functions (Host, Content-Length, Transfer-Encoding, Connection) and in `http.server.Headers{list: …}` (Date, Content-Type, Content-Length, Content-Encoding, Transfer-Encoding, Connection, Vary, Cache-Control, CDN-Cache-Control, Surrogate-Control, ETag, Last-Modified, Set-Cookie), without regard to case. A name that is a string literal, a const, or a `+` of them is checked. The diagnostic says how to set the value instead. A name decided at run time still panics with `http.BadHeader` when the headers are written
- `sober check` accepts a call that passes a mut local made inside a loop or a nested block together with an outer mut binding or a mut parameter to a function that is called recursively. Before, `sober check` rejected it with "core rule: call", while `sober build` accepted it and the program ran correctly. The cell of such a local is now made in the region of the outer binding
- Fixed: a program that uses one generic function or type with both `string` and `[]byte` (for example `task.Map` returning `[]byte` and `task.Try` returning `string` in the same program, or `Box[string]` and `Box[[]byte]`) stopped `sober build` with an internal type mismatch. The two instances shared one key. `sober check` accepted the program

### Performance

- A TLS connection of `tls.Serve` waiting for its next request keeps 12 KiB resident, down from 24 KiB (measured with 4,000 waiting connections). The per-connection part of `tls.Serve` runs inside the connection's task, and the runtime returns the unused stack pages of connections that keep sleeping. In a local measurement of json-tls (4,096 connections, median of 8 code layouts), cycles per request went down by 2.9%
- Rebuild after a one-line change is faster: 1,388 ms to 850 ms for 100,000 lines and 13.9 s to 8.6 s for 1,000,000 lines (8 workers, median of 9 runs on the same machine)

### bench/httparena

- A listener on port 8082 serves h2c (`http.server.ServeConn` with `proto: http.server.H2`) and `GET /baseline2`. meta.json lists the tests baseline-h2c and json-h2c
- The server is built with `--profile=main.prof`, the hot-code profile of the server (scripts/profgen.sh), so cold blocks are placed after the hot code
- The route table of the TLS listener is made per request instead of per connection. A TLS connection waiting for its next request keeps one page (4 KiB) less resident. In a local measurement of json-tls (4,096 connections, 8 code layouts), cycles per request went down by 3.6%

## v0.7.5 (2026-11-18)

This release raises resilience to attacks. All 27 checks of httparena's resilience suite now end as survived (25 on the tree before these changes, where tiny-chunk-flood and json-bignum hit the memory limit). When full, the server keeps accepting new connections, takes slots back from connections that sit idle, and decides admission by a byte ceiling. The HTTP server gets bounds on how long it waits to receive and send (deadlines). The property (kind) of a type parameter of a generic function is now inferred, and types that hold a region or mut can be type arguments. `@embed` can receive byte strings. It includes incompatible changes.

### Resilience to attacks

- `net.Serve` and `tls.Serve` keep accepting when admission reaches its limit (when `reject:` is not written). An accepted connection waits in a runtime queue per listener, and when a slot frees, the newest connection in the queue enters. When the queue goes over its limit, the connection that waited longest is closed (counted in the pool's `shed` of `task.Ledger()`). Before, accepting stopped, and the kernel dropped the SYN of new connections. With `reject:`, the server refuses at once without a queue, as before
- Only while connections are waiting for admission, the server cuts admitted connections to free slots: first those that received no byte since the previous sweep (about every 0.27 s; idle keep-alive connections and stalled peers), oldest first, then the slowest receivers. It does not cut anything when not full. The count goes to the new pool field `evicted` (separate from `timeout`, which counts deadlines)
- Admission is decided by a byte ceiling, not by a count. The pool ceiling is (`budget:` + `task.Fixed()`) × `conns:` when `conns:` is written, and otherwise what remains of the root ceiling (the memory ceiling of the process, from cgroup memory.max or else physical memory) minus the share of the waiting queues. A count ceiling exists only when `conns:` is written. The listener backlog is reset to a value derived from what remains of the root ceiling
- Added `net.Waiting()`. It returns the number of connections that the Serves of this process keep waiting (`waiting`) and the sum of the queue sizes (`limit`)
- The receive buffer of an accepted connection is fixed at 64 KiB once it has read more than 32 KiB in total (on the epoll path, when it is accepted)
- A task that grows past its reservation (`budget:` + the fixed cost) counts the excess as a borrow, and dies with `RegionExceeded{cause: budget}` when it goes over the ceiling of its pool or of the root. A `net.Serve` connection is closed without sending anything. Going over only the ceiling of a scope's `budget:` is recorded and does not kill the task
- Setups that cannot use io_uring (the epoll path) have neither the runtime queue nor the taking back of slots. When full, connections wait in the kernel's queue in arrival order

### Breaking changes

- A task that goes over a ceiling past its reservation dies (see "Resilience to attacks" above). Before, it was only recorded
- `std/http/server`: values that the application puts in a Response are checked, and `panic(http.BadHeader{...})` is raised when they cannot be written. This covers a status outside 200 to 999, a body on 204 and 304, a `Coded.encoding` that is not a token, an arbitrary header value that is not a field-value, and an arbitrary Date header. A second line of a field that the spec allows only once (Location, Content-Location, Content-Range, Retry-After, Server, Age, Expires, Content-Disposition, Strict-Transport-Security, X-Frame-Options) also panics. Other fields can be written twice
- `std/http/server`: a byte at or above 0x80 in the request target is a 400. Before, it was accepted
- `std/http/server`: an `OPTIONS *` that matches no route is a 204 (no body and no Allow; RFC 9110 9.3.7). Before, it was a 404
- A function declaration whose result is an anonymous function type is rejected. Before, check and build rejected a call to it, and accepted it when it was not called. An anonymous function value can be placed only in a parameter, a field of a struct or a union variant, or a local binding

### HTTP server

- Added bounds on waiting: `headWait:` (default 30 s; until the head is complete, including the keep-alive wait), `bodyWait:` (default 60 s; from the complete head until the body is received) and `sendWait:` (default 60 s; the longest interval in which sending makes no progress) of `http.server.ServeConn` and `ServeWith`, and `headWait:` of `tls.Serve` (default 30 s; until the handshake is done). When a deadline passes, the wait returns `io.Timeout`, and the connection is closed without sending anything. It is counted in the new pool field `timeout`
- Added `budget:`, `conns:` and `reject:` to `tls.Serve` (same meaning as in `net.Serve`)
- The response head carries a Date header (IMF-fixdate)
- The absolute-form target is accepted (RFC 9112 3.2.2). When it disagrees with Host, the target wins
- Parameters of chunked in Transfer-Encoding are checked against the grammar and ignored. Before, they were a 501
- A chunk size that does not fit in an int is a 400
- An HTTP/1.1 request with Expect: 100-continue gets `100 Continue` before the server waits for the body
- A 304 from Static carries the same `Vary: Accept-Encoding` as the 200 for the same request
- When a Static file's modification time is in the future, Last-Modified is capped at the current second (the second of the Date header). A two-digit year of RFC 850 is read in a 50-year window from the current year
- In a quoted-string boundary of multipart, a quoted-pair is always unescaped
- The runtime grammar check of contentType is removed (it cost about 440 instructions per request)

### Language and compiler

- The property (kind) of a type parameter of a generic function is inferred from the body. Type parameters carry no constraints. Types that hold a region (`[]int`, `string`, a struct that holds them), types that hold a mut slice, function values and generic recursive types can be type arguments. A type variable can be a map key. A type argument that does not meet what the body needs is rejected with `diag.KindArg`. `.sobi` files record `@kind`
- More positions read a value of a named function type: a function name or lambda given for a type-parameter parameter of a generic call without explicit type arguments, fields of generic structs and unions, multiple results, the tail of a block or an if expression, and the right side of an assignment
- The type arguments of a generic function are inferred from a variant literal of a generic union (`isSome(Some[int]{v: 3})`)
- A type rejection by check has a second line that states the failed rule in one English sentence (for example `the branches of this switch must have the same type (core rule: case)`). When the type of the body differs from the result type, the position is the tail expression of the body
- `@embed` can be received into `map[string][]byte`. The values are imm `[]byte`, and the contents need not be UTF-8 (UTF-8 is checked only for a `map[string]string` receiver)
- When the contents of `@embed` exceed the tree limit of one file (16,777,216 words), load fails with an error that names the file and its size. Before, it was a panic on an internal inconsistency. When an `@embed` file changes during a build, the build stops with `loader.EmbedChanged` (with the path) and writes no output
- When a parallel child of code generation or check dies and the work is redone sequentially, one line goes to standard error (the stage, that the output does not change, and the setting to raise). Before, it only became slower

### std

- `std/io`: added `ReadAt(f File, off int, n int) ([]byte, error?)`. It reads n bytes from byte off without moving the position of f
- `std/task`: added `Fixed()` (the fixed cost of a task in bytes). Added `timeout`, `evicted`, `conns`, `cut` and `borrowed` to the pools of `task.Ledger()`, and `borrowOver` and `borrowOverScope` to the whole
- `std/tls`: a large send that does not fit in the send buffer seals and sends the plaintext 64 KiB at a time. Before, it built the whole ciphertext in one buffer before sending
- `std/tls`: the declaration of a TLS connection includes the stack that stays resident while it waits (8 KiB)

### Performance

- `std/http/server`: a fast path packs a run of chunks whose size line is one digit in a chunked body. Parsing one 1-byte chunk went from 498 to 93 instructions
- `std/http/server`: a request waiting for its body is not reread until it is complete. A chunked body is decoded as it arrives
- In a local measurement against 0.7.4 (9 benchmarks, 16 workers, median of 8 alternating runs in two CPU placements), pipelined rps went down by 6.2 to 6.3% (cycles per request up by 6.5 to 6.7%). Most of it comes from the HTTP conformance changes (such as the Date header on every response). The resilience changes account for little of it. The other 7 benchmarks are within ±2%

### bench/httparena

- Added `POST /parse` (the endpoint for the attacks on body parsers)

## v0.7.4 (2026-11-16)

This release runs the run queue only in the order tasks became ready. p99 under a saturated load goes down. It includes an incompatible change, because `maxWait:` is removed. It fixes conformance errors of the HTTP server, and a bug that crashed the process under a saturated load. A SIGSEGV that is not a stack overflow now stops the process instead of being turned into the death of a task. When the compiler checks itself, the checker runs 28% fewer instructions, and the released compiler is now stage3.

### Order of the run queue

- A task that becomes ready enters the run queue of its worker and runs in the order it became ready. Before, the newest task was taken first, and only a task past the wait bound (100 ms by default) was taken from the oldest side. Taking the newest first and the wait bound are gone
- Incompatible change: `maxWait:` is removed from `net.Serve` and `tls.Serve`. `aged`, `late` and `maxLate` are removed from `task.Ledger()`. `maxWait` (the longest wait from becoming ready to running) stays, and is measured on every take. To migrate, delete the `maxWait:` argument
- Effect: compared with 0.7.2 on the same machine (16 workers, connection counts that match the upstream setup). p99 under a saturated load goes down
  - json-comp (1,024 connections): p99 from 100 ms to 2.7 ms
  - json-tls (1,024 connections): p99 from 98 ms to 1.1 ms
  - baseline (1,024 connections): p99 from 704 µs to 539 µs
- p50 goes up. For baseline it went from 67 µs to 411 µs
- rps (all four at 1,024 connections): baseline +2.4%, json-comp +4.1%, limited-conn −1.1%, json −0.8%
- At connection counts where the connection state does not fit in the cache (256 connections per worker), baseline rps is about 7% lower than with the newest-first order
- With one worker, spawn still runs the child first

### Breaking changes

- An invalid memory access (SIGSEGV) that is not a stack overflow is no longer turned into the death of a task. Before, every SIGSEGV was treated as a stack overflow, and with a trap in place it unwound as the death of a task (StackExceeded). Now it is StackExceeded only when the faulting address is in the guard of the stack that is running. Otherwise the process writes two lines to standard error (the address, the instruction position, and a note that this is a bug in the compiler or runtime, with the version) and ends with SIGSEGV (exit status 139 from a shell, with a core dump). It is not part of the panic exit codes of the language (101, 102)
- `std/math`: NaN is now a single value. `math.Bits` returns 0x7ff8000000000000 for every NaN. Before, the sign and payload of a NaN were visible through `math.Bits`. `math.Bits` is the only way to read the bits of a float, and the output of `FormatFloat` and `FormatFixed` in `std/convert` is unchanged
- `std/http/server`: the Host header is checked (RFC 9112 3.2). A request is a 400 when it is HTTP/1.1 without Host, has two or more Host lines, or has a value not of the form `uri-host [":" port]` (empty, or containing userinfo, a path, a space or a comma). HTTP/1.0 may omit Host
- `std/http/server`: a NUL, other control character or DEL in a header value is a 400 (RFC 9110 5.5). Only HTAB, visible ASCII and obs-text are accepted
- `std/http/server`: chunk extensions are read by their grammar (RFC 9112 7.1.1). A form outside the grammar is a 400. The values of extensions are still discarded
- `std/http/server`: the Transfer-Encoding value is read as a list of transfer-codings (RFC 9112 6.1). A grammar error, chunked not last, chunked twice, or Transfer-Encoding on HTTP/1.0 is a 400. A well-formed list with another coding or a parameter is a 501. Empty elements are skipped
- `std/http/server`: an HTTP version string not of the form `HTTP/DIGIT.DIGIT` is a 400, and a well-formed version other than 1.0 and 1.1 is a 505 (RFC 9112 2.3)
- `std/http/server`: a request line that reaches the head limit inside the target is a 414 (RFC 9112 3)
- `std/http/server`: added checks of the request line (RFC 9110, 9112)
  - A NUL or control character (below 0x20, including HTAB) in the target is a 400. DEL, `#`, `\` and bytes 0x80 and above are accepted as before
  - A CONNECT that matches no route is a 501 (the server does not implement CONNECT). Before, it was a 404
  - The asterisk-form (a target of `*`) is accepted only for OPTIONS. Other methods get a 400. Before, they got a 404. `OPTIONS *` is still a 404
  - A request line that reaches the head limit without a space is a 501 as a method that is too long. Before, it was a 431
- `std/http/server`: the trailer lines of a chunked body are checked with the same grammar as header lines (a tchar name, a `:`, no control characters) before they are discarded. A line that fails is a 400. Before, they were discarded without a check

### std

- `std/http/server`: added `HeaderList(r Request) []http.Field`. It returns all the headers of a request in the order received. Lines with the same name are separate elements. Names are lowercased (the same rule as `Response.headers` in `std/http/client`). Values are not copied. The credential headers (Authorization, Proxy-Authorization, Cookie) are left out (the same as `Header`)
- `std/http/server`: fixed a bug where a server whose handler opens a `task.Run` scope, spawns children with `task.Spawn` and joins them could crash the whole process under a saturated load (reproduced on 0.7.3). A child that could not be admitted ran in place on the parent task with the state of the parent's connection task, and another task overwrote the region that held the parent's live frames. It was reported as `panic: StackExceeded{}`, but it was not a stack overflow
- `std/tls`: fixed conformance errors found with tlsfuzzer
  - A ClientHello whose legacy_version is not 0x0303 is rejected with protocol_version, and one with malformed extension bodies or missing mandatory extensions with the matching alerts
  - An unencrypted record whose body exceeds 2^14 and a record whose decrypted plaintext exceeds 2^14 + 1 are rejected with record_overflow. An empty alert record and a Finished of the wrong length are rejected too. During the handshake, a content type that is not a record type is rejected
  - A record-layer error after the handshake (a record that is too long or cut short) sends an alert and then returns `BadRecord`. Before, it returned `Closed` without an alert
  - A connection that sent or received a fatal alert does not send close_notify. After the peer's close_notify, pending data is sent before close_notify is returned
- `std/http/server`: fixed a bug where a route with a storage policy (`cache:`) did not send the Set-Cookie returned by its handler (0.7.0 through 0.7.3)
- `std/http/server`: a response whose policy lets a shared cache store it (`Fresh`, `Shared`, `Unstated`, `Revalidate`) and that has Set-Cookie panics with `http.BadHeader{name: "Set-Cookie"}` when its headers are written. This does not happen in a program that passed check (the analysis below rejects it)

### Compiler

- check rejects a route whose policy lets a shared cache store the response when it can return Set-Cookie. It also rejects mounting such a route under middleware that can return Set-Cookie, and a single response that has both such a policy and cookies. Routes with Private or NoStore send cookies as before
- check rejected a route with a shared policy whose middleware returns the response it receives, or rebuilds it, when another route read a credential (a false rejection). Fixed
- Added the std-only annotations `@stored` (after a union variant) and `@personal` (after a struct type)
- When a child of parallel code generation or of check died from its budget, the compiler stopped with `panic: InvariantBroken{}`. The parent now redoes the same body sequentially
- Type comparison has a shortcut for a type compared with itself. When the compiler checks itself, the checker runs 77.6 G instructions instead of 107.8 G (−28%). The more types a program compares, the lighter its check

### Performance

- The region of an iteration is opened just before the first allocation in the body. An iteration that ends without allocating does not open it. On the subjects in bench/, instructions dropped by 5.43% for routing and 1.73% for jsonapi. Output, panics and memory limits are unchanged. The point where the depth limit (exit 102) is hit, and the depth printed then, can move to the shallower side
- `std/compress/flate` (encoding with history, used by the gzip responses of `std/http/server`): the temporary arrays of each block moved to the work area. The output bytes are the same. On the local benchmark (json-comp of bench/httparena, 4,096 connections, median of 8 code layouts), user-side cycles per request dropped by 1.31%
- JSON output (`json.Encode` and the JSON responses of `std/http/server`): growing the output buffer no longer fills the grown space with zeros. This uses an operation internal to std, limited to writes that are never read before they are written. On the local benchmark (the json test, 4,096 connections, median of 8 code layouts), user-side cycles per request dropped by 4.54% and rps rose by 1.17%
- `std/http/server`: for the last response of a keep-alive batch, the headers and body are written straight into the worker's send buffer and sent. The copy of the body into a separate array is gone. This is used on the io_uring path when the send buffer has room
- `std/tls`: the send buffer moved from a per-connection array (16.4 KB) to a reservation in the worker's send buffer. The per-connection state is smaller. The promises of `tls.Send`, `tls.Put` and `tls.Flush` are unchanged
- `std/http/server`: the request-line checks (in the breaking changes above) share one detection with the line-break check. A normal request takes 39 to 46 fewer instructions

### Distribution

- The released compiler is now stage3 (the compiler built by the stage2 that comes out of the bootstrap chain). Before, stage2 was released. The std L0 (the interface of each package) is baked in with the same steps as stage2. The release checks that stage3 builds itself to the same ELF (fixed point). The image (ghcr.io) is built from the published tarball, so it is the same binary

### bench/httparena

- Added `/spec` and `/spec/headers` (the compliance tests of HttpArena) and `/async-db` (a test that queries PostgreSQL through a `std/pg` pool). Upstream, `/async-db` is a reference test that does not count toward the composite score

## v0.7.3 (2026-11-14)

This release changes how a delayed response is sent. It also reorganizes the documents around value orientation. The rules of the language have not changed.

### std

- `std/http/server`: a response from `http.server.Delayed(ms, r)` is now sent directly by the runtime when its delay expires. Before, the expiry woke the task and the task sent the response. On the local benchmark (async, 24,000 connections), user-side cycles per request dropped by 46% and p99 went from 141 ms to 73 ms. The lower bound of the delay (never sent earlier than `ms`) is unchanged
- With the change above, the order of sends under saturation changes. Before, the most recently expired response was sent first. Now responses are sent in the order they expire. The median is slightly later and the slow tail is shorter
- `std/http/server`: the method, path and query of a request are cut at the positions of their ASCII delimiters. Before, each cut ran a UTF-8 check
- `std/convert`: formatting an integer as decimal text is faster. `ParseInt` gained a fast path for 18 digits or fewer

### Compiler

- A large immutable value is passed to a parameter as a one-word address. This applies to immutable structs, unions and `T?` over 8 words that do not contain a map. Before, the value was copied. The meaning of a program does not change
- The wording of the const parameter diagnostic was fixed ("is a const seat" → "is a const parameter")

### Documents

- Added a document on value orientation ([docs/value-oriented.md](docs/value-oriented.md); Japanese: [docs/value-oriented.ja.md](docs/value-oriented.ja.md)). It explains the idea at the center of Sober in one piece
- The opening of the README now explains value orientation. The pillars section was reorganized into "Properties derived from value orientation" and "Four pillars"
- The wording of language rule F-16 was fixed. The lambdas that cannot capture a `mut` binding are the ones that are not inlined (a lambda in a value position, and a lambda passed as a borrowed argument of a value call). A lambda inlined at its call site can capture one. The implementation already worked this way; the text had not kept up
- Fixed descriptions that had gone stale: the paths a recursive type declaration may go through (including the contents of `T?` and function types), SQL injection (with `std/pg` the SQL text must be a const, so it cannot be written), the shape of `std/pool` (it returns no reference and copies values), and the list of environment variables the runtime reads
- The data race section of the security guide now explains domains
- In the Japanese standard library reference and CLI document, two headings were renamed to the settled terms

### Measurements

Requests per second against v0.7.2, on a setup close to the official HttpArena one (EC2 c6a.metal, 64 server workers; median of 6 rounds):

| Test | vs v0.7.2 |
|---|---|
| async (32,000 connections) | +10.7% |
| baseline (4,096 connections) | +1.8% |
| limited-conn | +1.4% |
| json-comp | −1.2% |

For the fixed-rate latency tests (latency-10k, latency-1m, 8gbit), p99 and mean are unchanged within the round-to-round spread. The cause of the small drop in json-comp is under investigation.

## v0.7.2 (2026-11-13)

The release that cuts the fixed cost of one HTTP request. The fixed cost that grew from v0.6.6 to v0.7.1 is back below v0.6.6 (on the local pipelined benchmark, instructions per request are −27% and cycles −33% against v0.7.1). Domains no longer take more work to wake the next task when many tasks are waiting, so throughput no longer drops when there are more connections than PostgreSQL pool slots. std/pg receives a row in one pass and makes the statement cache and the pool's cleanup cheaper. The default CPU pinning of server workers goes back to the form used up to v0.7.0.

### Language

- Newly accepted forms (check, build or both used to reject them; both now accept all of them):
  - Reading a field or an element's field of the result of calling a function value (a field of function type, or a lambda bound to a local variable): `s := r.f(x); s.ok`, `xs := r.f(x); xs[0].ok`, `t := r.f(x)?; t.ok` — check used to reject them
  - An if expression whose arms are untyped constants (`if v { 1 } else { 0 }`) in a position that expects a byte or a named scalar (a return value, an argument, append, an element of a slice / map literal) — build used to reject them
  - The same if expression in a struct field (`T{b: if v { 1 } else { 0 }}`, `U{p: if v { 80 } else { 443 }}`) — check and build used to reject them
  - An untyped numeric const or a character literal in a byte field (`T{b: K, c: 'a'}`) — check used to reject them
  - `delete(m, k)` on a `mut map` parameter (in the body of a function that also has other parameters) — check used to reject it
  - A constant expression (`1 + 2`) still cannot be placed in a byte context (check and build both reject it)

### std

- `std/compress/gzip` / `std/compress/flate` (encoding with history — the gzip responses of std/http/server): the fixed cost of estimating the recorded trees and of rebuilding their canonical codes is smaller (the output bytes are unchanged). On the local bench/httparena json-comp, cycles per request −1.7% (median over 8 code layouts, lower on all 8)
- `std/pg`: `pg.ColJsonText(r, i) (string, error?)` — reads the text of a json / jsonb column as a string. `json.Put(mut o, pg.ColJsonText(row, i)?)` puts it into a response as is (no need to write `string(pg.ColJson(row, i)?)`)
- `std/pg`: json / jsonb columns are also checked for UTF-8 when the row is received (the same treatment as text columns). A row with an invalid byte sequence is a `Protocol` error when it is received (before, the error appeared only when the user converted the bytes to a string). Reading text / json columns as strings does not check them again
- `std/task`: `task.Ledger()` gains `late` (the running count of tasks that ran after waiting longer than the wait bound D) and `maxLate` (the largest overrun, wait − D, in ns; reading it resets it to 0)
- `std/task`: `task.Ledger()` gains `parkShallow` / `parkDeep` / `parkDeepWin` / `parkSwap` (running counts of connection tasks that parked shallow, parked holding the worker's stack area, parked deep at a shallow point because the area's window held data, and swapped stack areas with the worker just before parking shallow — the receive wait after a deep wait). `parkDeepWin` counts, for example, a connection that waits with a partial request in its receive region
- `std/net`: the accept loops of `net.Serve` now inherit `maxWait:` too. Before, only the loops kept the default 100 ms, so under loads that reconnect often a `maxWait:` shorter than 100 ms had no effect (a loop stayed at the bottom of the run stack and the overdue tasks above it could not be rescued)
- `std/time`: `time.Now` / `time.Mono` / `time.Since` read the clock through the vDSO (`__vdso_clock_gettime`). Before, every call was a clock_gettime syscall (locally on WSL2, ≈300 ns → ≈25 ns per call). Without a vDSO they fall back to the syscall as before. Every std entry point that reads the time — `std/pg` deadlines, `std/http/client` elapsed time, `std/uuid` V7 and the rest — goes through this path. Startup is unchanged for programs that never read the clock (the vDSO address is looked up on the first read)
- `std/pg`: the pool scans for connections whose borrower died only when some borrower has died. Before, every `pg.With` looked at every slot of the pool (336 instructions per slot — proportional to the pool size)

### Runtime

- The machine stack of a std/net Serve connection task is split in two: the frame of the connection's body stays at the top of the task's own block, and the calls below it run on a per-worker stack area. When the task parks it keeps the area it was running on and the worker takes the task's area in exchange, so the stack pages touched while running stay on the worker's warm area. A body whose frame does not fit the room at the top of the block runs in the previous contiguous form. Memory per connection is unchanged (async with 24,000 connections: RSS and page tables at the level of the previous form). At the point that waits to receive the next request, the task drops the frames below the body and parks without holding an area (a shallow wait) — a sleeping keep-alive connection keeps 8 KB resident instead of 12 KB. A connection that slept inside the handler (Sleep and the like) swaps the area it holds with the worker's before parking for the next receive. On the local bench/httparena (12 workers, median over 8 code layouts): baseline with 4,096 connections −7.6% cycles per request and −29% reads from DRAM, limited-conn (frequent reconnects) −18%, async with 24,000 connections on par (+0.2%). The per-request region window of a connection that parks for the next request now lives on the worker's stack area as well (the area window — a connection that sleeps deep keeps it with the area), so a sleeping keep-alive connection keeps 4 KB resident instead of 8 KB. Median over 8 code layouts: cycles baseline ±0%, pipelined +0.7%, async −0.3%, json +0.3%, limited-conn −6.4%; RSS baseline 71 → 55 MB, json 126 → 112 MB
- For server-shaped programs (std/net's Serve, no `SOBER_WORKERS`), the default CPU pinning goes back from v0.7.1's "the CPUs sharing an L3 cache" to one CPU per worker (the form up to v0.7.0). On HttpArena's Zen 2 box the p99 of latency-1m was about 20 times that of v0.7.0 (it did not reproduce on other boxes, and the cause is not established). The L3 groups remain available with `SOBER_PIN=1` (`2` = one CPU, `0` = off)
- The wording of the promise about the wait bound D under saturation changed: "a task that has waited longer than D runs, in deadline order, before tasks whose deadline has not come yet. How many tasks ran past D and by how much can be read from `late` / `maxLate` of `task.Ledger()`". The previous wording (a runnable task runs within D) could not always be kept, because a task runs until it yields and runnable tasks do not move to another worker. The scheduling order itself is unchanged
- The wait queue of a domain's `Await` is split into "the queue of sleeping waiters" and "a mark for waiters already woken". When a task that finished a body woke the next waiter, it checked the waiters that had been woken but had not run yet, one by one (while holding the lock — about 1,150 checks per request with 1,024 connections and a pool of 250). Now it wakes the one waiter at the head of the queue. Arrival order, the wait bound and poisoning mean the same as before
- Sending a response on a plain keep-alive HTTP connection no longer sleeps until the send completes (the fused send and receive). The response is copied into the worker's send area and the task goes on to wait for the next request without sleeping on the send. Wake-ups stay at one per request, the stack at the point that waits for the next request is 304 B shallower, and the response's work area is not held while waiting. When the peer reads slowly, the kernel finishes the rest of the send (neither that connection nor others stall). A send error is returned by the next receive on the same connection (`http.server.ServeConn` returns the same labels). The public `net.Send` stays synchronous. On the local HttpArena profiles throughput and percentiles are unchanged (rps ratio 0.99–1.03). `SOBER_NET_FUSE=0` turns it off

### Compiler

- Wider region elision: a function no longer needs to open its own region when its allocations all go to the caller's region, or when its callees allocate only on the failure return path. A relocate that copies nothing (its destination is the depth at the function's entry) is removed. About 40% of the instruction cut per HTTP request comes from here (local callgrind, pipelined, one worker: 5,996 → 5,343). It also helps the compiler itself: building the compiler takes 0.37 G (0.3%) fewer instructions, and the output is 125 KB smaller
- In `return g(…)`, when g's result type is the same as the function's own, the function passes its own result location straight to g and skips copying the result. On `/pipeline` of bench/httparena this saves 123 instructions per request, and 228 on a request with 8 header lines
- The address of a global is rebuilt where it is used instead of being kept in the frame (an address defined outside a loop and used inside it stays in a register and is not rebuilt). An address computation whose index is the constant 0 folds into its base address
- Slot sharing (reusing locations inside a frame) now also applies to functions whose locations total less than 128 words. The frames of all functions in bench/httparena shrink by 12% in total (together with the result forwarding above). Compile work grows by 0.6%
- The region elision check now repeats until no more functions can be elided. Before, the caller of a function that failed the check once stayed failed even after that function became elidable later. On bench/asyncdb this saves 1,456 instructions per request
- The tail of a byte scan (loops of the form `while i < n && b[i] != c`, and UTF-8 validation) is now read once as the last 16 bytes, overlapping what was already scanned. Before, the remainder shorter than 16 bytes was checked one byte at a time. On `/pipeline` of bench/httparena this saves 85 instructions per request, and 59 on a request with 8 header lines
- A function containing a scan block now saves, on entry, only the xmm registers that block actually writes (24 fewer instructions per request)
- When build failed in the lower stage, it reported a check error from another top-level declaration (hiding where the build actually failed). It now reports the check line only when the check error is in the same declaration, and the lower position otherwise

### Tools

- Documentation: the domain section of the concurrency guide (docs/guide/concurrency) is expanded — what a domain is and when to use one, examples of `Update` / `Read` / `Await`, wait order, deadlines and observation, poisoning, the forms that cannot be written and why, and std/pg's pool
- `bench/pgstub`: a stand-in that speaks only the PostgreSQL wire protocol (plaintext, trust, extended query, a fixed table). It measures the server's own cost with PostgreSQL's CPU taken out

### Fixes

- Reproducible builds (since v0.6.5): two string literals whose bytes pack into the same 8-byte words but differ in length (`"/"` and `"/\0"`) became two read-only data entries with the same key in the build cache, and a build that reused the cache while lowering in parallel could swap the references between them. The program behaved the same (the bytes read are the same), but the executable could differ from an uncached build. Such literals now share one entry
- Miscompilation (memory safety, since v0.5.0): a byte-scanning loop that the optimizing backend vectorizes (`while i < n && b[i] != ';' { i += 1 }` and the like) read 16-byte blocks from its start index without checking its sign. Started at a negative index (where the loop panics on its first iteration), it read before the slice and, when no stopping byte was there, went on from index 0 or later, so the panic was lost (for example `scan(b, -8, 40)` returned 40). Started within 16 of the largest int, the index + 16 overflowed and the loop read far outside the slice. Both now panic at the same place as without optimization
- Memory safety (since v0.7.1): when `task.Await` on a domain whose state holds a slice or a map actually waited, the state was copied into the region of the calling task after the wake-up, and the copy became the domain's state from then on. That region is reclaimed after the call, so the value the body returned (a clone of the state, a string) and the `Update` writes of other tasks shared the same memory, and the received value turned into later writes (at random with 2 or more workers; with 1 worker too when the caller builds strings afterwards). An `Await` that did not wait, `Update` and `Read` were correct. The state now stays in the domain's place after a wait
- Miscompilation: when a function returning a large struct (in a function whose locations total 128 words or more) wrote to a mut parameter inside `defer`, and the caller did not read that argument after the call, the returned value was mixed with what the defer wrote (for example `func g(x mut R) R { defer bump(mut x); return R{…} }` called as `r := g(mut x)`). The same happened through an indirect call via a field of function type. Only the default backend (x86-64) was affected; `--via=ll` was correct. The location of the returned value and the location of a mut argument no longer overlap during the call
- std/http/server dropped `Set-Cookie` from responses it compressed with gzip (a body of 1 KB or more with a compressible Content-Type, or a stream of unknown length, to a client that accepts gzip). The response head no longer depends on whether the body is compressed
- Two oversights in the region elision check: each call to certain functions (such as a call that receives the result of a function that builds its value directly into a destination) left a temporary allocation (24 B and the like) in the caller's region. It was not a memory-safety problem, but the allocation was not reclaimed until the caller's region was left

### Performance

- HTTP — bench/httparena (our own yardstick: it uses HttpArena's load generator and request files but is not an official HttpArena result). On a 16 vCPU GitHub Actions box (AMD EPYC 9V74), with 8 CPUs for the server, measured alternately round by round against v0.7.1 in the same job (every profile, median of 5 rounds, 4,096 connections). The server starts without `SOBER_WORKERS` (the worker count comes from the allowed CPUs; CPU pinning is the default):

  | Profile | Requests/s (vs v0.7.1) | CPU/request (vs v0.7.1) | Peak RSS (v0.7.1 → this release) |
  |---|---|---|---|
  | pipelined | **+26.2%** | −20.8% | 79 → 96 MB |
  | baseline | **+7.2%** | −6.9% | 64 → 50 MB |
  | async | +2.8% | −1.1% | 401 → 401 MB |
  | json-tls | +0.9% | +1.3% | 239 → 234 MB |
  | json-comp | +0.7% | −0.6% | 81 → 81 MB |
  | json-comp-16k | −0.4% | +0.6% | 277 → 276 MB |
  | json | −1.5% | +1.4% | 104 → 90 MB |
  | limited-conn | −6.7% | −2.7% | 73 → 73 MB |
  | 8gbit | (fixed rate) | −7.4% | 73 → 61 MB |
  | latency-10k | (fixed rate) | −6.7% | 27 → 23 MB |
  | latency-1m | (fixed rate) | −4.8% | 27 → 26 MB |
  | latency-500k-8cpu | (fixed rate) | −4.7% | 28 → 27 MB |

  - The −6.7% on limited-conn is a phase where the load generator's CPU (gcannon, 8 threads) is the bottleneck, not a server regression. The server's CPU/request is −2.7% and p99 goes from 102 to 9.8 ms. When the server's workers go idle and sleep more often, the cost of waking them lands on the load generator's CPUs. Locally, with more CPUs on the load side, the direction reverses (the lighter server is ahead by 6.3%)
  - Memory: peak RSS goes down on baseline and json (an idle keep-alive connection keeps 4 KB resident instead of 12 KB). On pipelined, peak RSS is +17 MB (page tables go down from 37 to 24 MB), and on json-tls page tables go up from 62 to 77 MB. The source of these two is not identified yet and will be looked into in the next release
  - The change that landed after this measurement (the fix to the build cache key) does not change the server's code

- The cost of one pipelined request — local (WSL2, AMD Zen 5). The server has 8 workers (CPUs 0–7; with `SOBER_WORKERS=8`, so no CPU pinning) and the load runs on 8 other CPUs (4,096 connections, 16 requests per pipeline). 8 builds with different code layouts, measured alternately for 4 rounds; the median over layouts of each layout's median:

  | | v0.6.6 | v0.7.1 | this release |
  |---|---|---|---|
  | instructions / request | 5,371 | 5,791 | **4,200** |
  | cycles / request | 2,283 | 2,792 | **1,878** |
  | requests / s | 5.05M | 4.48M | **5.52M** |
  | size of the code run on every request (total of 64 B lines run 0.5 times or more per request) | 23.9 KiB | 27.3 KiB | **22.4 KiB** |

  - From v0.6.6 to v0.7.1, instructions per request grew by 7.8% and cycles by 22%. Cycles grew more than instructions because the code run on every request swelled to the edge of the L1 instruction cache (32 KiB) and instruction cache misses went up. This release brings both below v0.6.6
  - What was cut: scanning the request head 8 bytes at a time, a header position table of 2 words per header, writing the response head straight into the output buffer, no longer passing `Response` around by value, a fast path in `utf8.Check` for short all-ASCII input, and the compiler's region elision (above)

- async-db (PostgreSQL) — local (WSL2, AMD Zen 5, one 24-CPU machine that also runs PostgreSQL 18). Server on 12 CPUs, load with 8 threads, a pool of 250:
  - Requests / s with 1,024 connections (more than the pool): 23–25K → 50–57K before and after the domain fix, the same level as with 260 connections (≈ 55K). Lock waiting per request: 230–540 µs → 1–2 µs
  - Server user CPU per request: 75–99 µs → 35–50 µs before and after the std/pg changes (row receiving, statement cache, pool cleanup, UTF-8 checks). On this machine requests / s are capped by PostgreSQL's CPU (160–270 µs per request), so the server-side cut hardly shows in requests / s
  - Against Go's pgx (a copy of the upstream go-stdlib entry), measured alternately on the same machine: 1.6–2.25 times the requests / s (in one pair Go came out ahead). The median response time is shorter than Go's, but the p99 is longer

## v0.7.1 (2026-11-11)

The release of domains — long-lived shared state — and a PostgreSQL client. Many tasks updating one state (a connection pool, a counter, and so on) can now be written without writing locks (`task.NewDomain` / `Update` / `Read` / `Await` — bodies run one at a time, and because a body does not wait and does no io, a lock-ordering deadlock cannot be written). std/pg is a PostgreSQL client over wire protocol 3.0 with TLS 1.3 + SCRAM-SHA-256-PLUS by default, transactions and a connection pool. The HTTP server builds JSON responses with a two-pass encoder, and the fixed cost per request is lower. The limited-conn regression of v0.7.0 (−11.5% on the 64-worker box) is fixed.

### Language

- Domains — serialized shared state (spec section 10.8, section 5 of the [concurrency guide](docs/guide/concurrency.md)): `task.NewDomain(s, init, wait:)` makes a domain that holds one state inside scope `s`, and `task.Update` (write), `task.Read` (read) and `task.Await` (wait in arrival order until `when:` holds; past the bound `wait:` it returns `io.Expired`) apply their bodies one at a time
  - What a body promises: it does not wait, does no io, does not call another domain and does not panic explicitly. There is no form that waits while holding a lock, so lock-ordering deadlocks cannot be written
  - Which task enters first is a "recorded input", like input from a file or the network, in the table of determinism promises (with the order fixed, the result does not depend on the schedule — proved by extending the Lean Kahn theorem with an oracle)
  - A domain whose body died is poisoned; from then on a call kills its caller with `task.Poisoned{}` (it does not go on with a half-written state)
  - A domain can be captured and passed as a function argument (also inside a struct field). It cannot be a scope's value, a task's result, a channel payload or a function's result (its state disappears at the exit of the scope that made it)
  - The state can hold mutable containers (mut slices / mut maps — nested ones too). The initial value is copied into the domain and a body's value is copied out to the caller, so the state's containers cannot be written from outside the domain
  - The checker rejects by name, with a rewrite to use, the writes a body may not do: adding region-holding values to the state (append and friends — through an alias of the state too), storing the domain where it would outlive the scope that made it, and passing the state as a mutable argument (allowed when the callee's body shows that it writes it by the same rule as the body)
- Const slots, `@const(p, …)`: an argument for a marked parameter must be a string whose text is fixed at build time (a literal without interpolation, a const, or `+` of those) or the caller's own `@const` parameter. std/pg's SQL text sits in such a slot, so concatenating user values into SQL text (SQL injection) cannot be written (values go in as arguments)
- Newly accepted forms (check used to reject them without a message; build accepted them): a union variant built inside a function (including region-holding payloads), another package's typed const (`http.OK`) passed to a `T?` parameter or read back by `check --split`, and reading a slice inside the expansion of a function with mut parameters

### std

- `std/pg` (new): a PostgreSQL client (wire protocol 3.0, extended query)
  - Connecting: `pg.Open(url, k, policy:)` (k receives the connection `Conn`; it is closed when k returns). TLS 1.3 + SCRAM-SHA-256-PLUS (with channel binding) is the default, and the certificate chain is always verified. Only the three `dangerously…` fields relax this. The password is `@secret`
  - Statements: `pg.Exec` / `pg.Script`; rows with `for r <- pg.Query(c, sql, args: …)? { … }` (leaving the body with ? / return / break reads and drops the remaining rows and keeps the connection). SQL text sits in a const slot; arguments are the 12 variants of `pg.Value`, encoded to match the server's types; statements are prepared once per connection and text
  - Reading rows: `Col` / `ColInt` / `ColString` / `ColTime` / `ColUuid` / `ColJson` / `ColNumeric` (`Scaled`) and more, `IsNull`, `Width`
  - Failure labels: `Server` (with SQLSTATE and hint), `Auth`, `Tls`, `Dns`, `Closed`, `Protocol`, `BadUrl` and more
  - Transactions: `pg.Tx(c, k, isolation:, readOnly:)` — COMMIT when k ends normally, ROLLBACK when k leaves with ?. Nesting is SAVEPOINT throughout. If k swallows a statement error and ends normally, the transaction is rolled back and `Aborted` is returned. There are no automatic retries
  - Connection pool: `pg.OpenPool(url, k, size:, wait:)` and `pg.With(p, k)`. The type `pg.Pool` pairs a domain with a holding table and can be passed as an argument to a named handler. A connection goes back to the pool only when k returns normally, outside a transaction and with nothing left unread (otherwise it is closed). The pool reclaims connections from borrowers whose task died. The name is `OpenPool` because a function `Pool` would collide with the type `Pool` (the same pairing as `Open` → `Conn`)
  - Round trips with real PostgreSQL 17 / 18 (TLS / plaintext) are checked by `scripts/pgoracle.sh`
- `std/task`: the four domain calls and `Domain[S]`; `task.Ledger()` gains `domains` (one row summing all domains, `DomainView{waiting, maxWait, expired, poisoned}`) and `pin` / `pinGroups` (how workers are pinned to CPUs)
- `std/http/server`: `Delayed(ms, r)` — a response sent after a wait. While waiting, the connection task holds neither the handler's stack nor the request's region (the send time is the same as sleeping with `os.Sleep` in the handler before returning, and the footprint is that of a keep-alive connection). Pipelined order does not change
- `std/http/server`: `Unstated{}` for `Cache` — writes no Cache-Control line (it leaves storability to the recipient, so it is on the may-be-shared side, `@shared` — only allowed on a route's row). The default `private` is unchanged
- TLS client (http/client and pg): secp256r1 (P-256) key exchange. X25519 stays preferred; when a server asks for P-256 with a HelloRetryRequest, the client follows (PostgreSQL 17 and earlier accept only P-256 by default)
- analyzer: a construction that gives a std `dangerously…` field anything but a literal false is a warning every time (acceptance unchanged, no way to silence it — it goes away when the setting is safe again)

### Runtime

- For server-shaped programs (std/net's Serve, no `SOBER_WORKERS`), workers are pinned to "the CPUs sharing an L3 cache ∩ the allowed set" instead of one CPU. The groups are read from sysfs; when they cannot be read, pinning falls back to one CPU. `SOBER_PIN=0` turns pinning off, `1` = groups, `2` = one CPU (for comparison)
- The chain of deadline waits is doubly linked (O(1) removal), and the deadline scan keeps a lower bound. The O(n²) cliff with many connections that have deadlines is gone (16,000 connections, W12, Serve with a deadline: 45–49K → 453–475K requests/s — local. The instruction count of the production shape without deadlines is unchanged)
- The wait queue of a domain's `Await`: a waiter whose `when:` (a literal lambda with no captures) is already known to be false is not woken again until the state changes. The chain of wakeups with many waiters (wakeups proportional to the number of waiters at each exit) is gone (1,024 waiters on one domain, W1: 596K → 6.3K instructions per acquisition — local). Arrival order, the wait bound and poisoning mean the same as before
- An error value is now a fixed 4 words: a tag and a list of labels. The label with the largest fields in a program no longer widens the error slot of every function (importing std/pg keeps the deepest frame of an HTTP connection task at 2,112 B — 2,688 B with the previous representation). Labels with fields allocate only on the failure path
- The headroom at the top of a task's stack goes from 2 to 3 KiB. The deepest stack of one keep-alive HTTP request had only 16 B left in the old budget (going over adds 4 KB of resident memory per connection). The new stackcheck gate watches the depth

### Tools

- Documentation: a concurrency guide (docs/guide/concurrency — tasks, channels, domains) and a PostgreSQL guide (docs/guide/postgres — connecting, statements, rows, failures, transactions, the pool)
- `bench/httparena`: `perf.sh json-tls` (perf attribution for json-tls), `WRK_THREADS` for `local.sh` (wrk threads for json-tls — defaults to the load side's CPU count; upstream uses 64) and a busy column for the load side's CPUs
- `bench/httparena`: `SOBER_UPSTREAM_FORM=1` measures with the same launch shape as the upstream entry (no `SOBER_WORKERS` = CPU pinning on)

### Fixes

- The limited-conn regression of v0.7.0 (−11.5% on HttpArena's 64-worker box): every time a connection was re-established, the madvise that returns the window's pages sent TLB shootdowns to every worker's CPU. Pages are now returned only the first time per task block (local W8 page faults 36,004–45,919 → 91–114)
- The TLS client regenerated the random in the second ClientHello after a HelloRetryRequest (a violation of RFC 8446 4.1.2 — Go's crypto/tls server rejects it)
- check rejected, without a message, a union variant built inside a function, another package's typed const, and slice reads inside an expansion (build accepted them — see "Newly accepted forms" under Language)

### Performance

- HTTP — bench/httparena (our own yardstick: it uses HttpArena's load generator and request files but is not an official HttpArena result). On a 16 vCPU GitHub Actions box (AMD EPYC 9V74), with 8 CPUs given to the server, alternating with v0.7.0 round by round in the same job (median of 5 rounds, 4,096 connections). This time it is a same-box A/B on one box generation:

  | Profile | Requests / s (vs v0.7.0) | CPU / request (vs v0.7.0) |
  |---|---|---|
  | json-comp | +12.2% | −10.8% |
  | json-comp-16k | +10.2% | −8.9% |
  | async | +3.9% | −3.6% |
  | baseline | +2.3% | −2.2% |
  | pipelined | same | same |

  - The json-comp gain comes from the two-pass encoder for JSON responses (estimate an upper bound, allocate once, write by position). The same encoder also serves JSON responses on the TLS path
  - async memory (cgroup): peak 847 → 670 MB, pagetables 153 → 66 MB — a delayed response (`Delayed`) holds neither the handler's stack nor the request's region while it waits, so a sleeping connection's footprint is that of a keep-alive connection
  - The baseline gain comes from a lower fixed cost per request (a single pass over the query, and the header position table and the response head written into the caller's buffer)
  - The two changes that landed after the table was measured (the wait queue of a domain's `Await` and the error representation) stay within ±2% on all 12 profiles in a before/after A/B alternating on the same 16 vCPU box (no regression)
  - On this 16 vCPU box json-tls shows −19% against v0.7.0. This is a phase where the server got faster and the load generator (wrk, 8 threads × 4,096 connections) became the bottleneck, not a server regression. Measured in the upstream shape (wrk with 64 threads) against a 64-CPU server (EC2 c6a.metal, AMD EPYC 7R13), requests / s are +1.9% and CPU / request −10% against the version before the JSON encoder

## v0.7.0 (2026-11-08)

The release that reworks imports. A qualifier is now every segment of the import path (`std/http/server` → `http.server.Serve`), and a `sober.mod` at the build root declares the module's name and its local dependencies. std fills in the pieces web applications were missing: password hashing, cryptographic randomness and UUIDs, time and time zones, cookies, versioned sessions, a stub DNS resolver, and an HTTP client that always verifies the certificate chain. `std/http` is split into the server (`std/http/server`), the client (`std/http/client`) and the shared vocabulary (`std/http`). deflate keeps a record of recent Huffman trees so a connection with similar bodies does not rebuild them, which makes the HTTP server's gzip responses faster. At startup, the runtime now locks in W^X (Linux 6.6 and later).

This release has many breaking changes; when upgrading from 0.6.7, start with the "Migration" section below.

### Migration

Steps to move 0.6.7 code to 0.7.0:

1. Use every segment of the path as the qualifier. With `import "std/compress/gzip"`, `gzip.Encode` becomes `compress.gzip.Encode`; with your own `import "util/strings"`, `strings.X` becomes `util.strings.X`. `std/` is dropped (`import "std/json"` is still `json.X`). Single-segment paths do not change. A file-local alias, `import gz "std/compress/gzip"`, shortens a long qualifier
2. Move HTTP server code to `import "std/http/server"` and change `http.X` to `http.server.X` (`http.server.ServeConn`, `http.server.Request`, `http.server.Text`, …). Only the shared vocabulary stays in `std/http` (`Field`, `BadHeader`, `StatusCode` and consts such as `http.OK`)
3. The named argument `compress:` of `ServeConn` / `ServeWith` is now `compression:`
4. Follow the renames (listed under "Breaking changes"). Renamed labels also affect `catch` and `switch` arms
5. If a response wrote Set-Cookie as an arbitrary header, move it to `Response.cookies` (`[]http.server.SetCookie`); an arbitrary Set-Cookie header now panics with `BadHeader`
6. If a gzip response body must depend only on the response body (for a content-addressed cache, say), use `compression: http.server.Gzip{fresh: true}` (the default now uses a per-connection record — see below)

### Breaking changes

- The qualifier is every segment of the import path (only `std/` is dropped). The old spelling that referred by the last segment alone is no longer accepted. Every path segment must be a lowercase identifier that is not a keyword. A local binding with the same name as a qualifier's root segment (the `http` of `http.server`) is an error
- `std/http` is split in three: the server API moved to `std/http/server` (`http.Serve…` → `http.server.Serve…`, `http.Stream` → `http.server.Stream`, and the rest). `std/http` keeps only the shared vocabulary
- `compress:` of `http.server.ServeConn` / `ServeWith` is now `compression:` (it collided with the root segment of `std/compress`)
- Labels for malformed input are now `Bad…`: `convert.InvalidInt` / `InvalidFloat` / `InvalidBool` → `BadInt` / `BadFloat` / `BadBool`, `json.InvalidJson` → `BadJson`, `strings.InvalidUtf8` / `env.InvalidUtf8` → `BadUtf8`
- Out-of-range labels are now `…OutOfRange`: `json.IntRange` → `json.IntOutOfRange`
- `compress.flate.Prepare` → `compress.flate.NewWork`
- The position parameter of `crypto.chacha20.XorKeyStreamAt` is now `off` instead of `at` (positional callers are unaffected)
- `std/tls/record` is no longer public (`std/internal/record`)
- `crypto.rsa.MontSelfCheck` / `crypto.rsa.SelSelfCheck` / `crypto.sha256.ShaSelfCheck` / `crypto.x25519.FeSelfCheck` are no longer public (they moved into each package's tests)
- Set-Cookie can only be written through the typed field `Response.cookies`. An arbitrary Set-Cookie header panics with `BadHeader{name: "Set-Cookie"}`
- A field of another package's struct that holds mutable contents (a mut slice / map) cannot be given a value even in a composite literal (reading and writing it were already rejected). A literal from outside leaves the field out (zero value: empty contents). This closes a hole through which std's immutability promises (the results of `table.Freeze` and `strings.Clone`) could be broken from outside
- Calling an optional function value (`F?` — a field, a map read, an element of `[]F?`) without narrowing it is now rejected by name in both check and build (build used to accept it and crash on nil)
- A func with results whose body ends in a call expression statement other than panic is rejected (check used to take the last value as the result)

### Language

- Imports and packages (spec chapter 8): the qualifier is every segment of the import path. An aliased import replaces the whole qualifier. The root segment of an import path lives in one namespace of "names in the tree" (std roots, dep names, root directories of the starting tree); collisions are rejected rather than resolved by priority
- `sober.mod`: an optional single module declaration at the build root (cwd). `module "example.com/app"` (the last segment is the name), `dep "../kv"` / `dep kv2 "../kv"` (a dependency by local path — import paths are written from the name in the tree, and the origin appears only in sober.mod), `alias stdjson "std/json"` (renames a std root to resolve a collision). Directories above the root are never searched. In this version a dep must be a local path; versions, other origins and deps of deps are rejected by name
- How this differs from Go (the qualifier, where the origin lives, how the root is found, how collisions are resolved) and the naming conventions (a package name is one lowercase word; parameters and fields are nouns) are tabulated in language.md section 20 (in Japanese)
- Conversion to a named function type, `W(e)`: puts a lambda, a named function or a W value in the value position of W. A named function can be passed as an argument when calling a function value
- A call with named arguments can be a for generator: `for x <- g(a, n: v)? { … }`
- Newly accepted forms (previously rejected by either check or build): storing into a struct's mut map field `s.m[k] = v`, compound assignment to a list element `xs[i] op= v`, renaming field bindings `case A{e: inner}`, unions with a single variant (recursive and generic ones too), recursive values in a cell, passing a named function to a generic named function type
- Rejections that had no message now name the problem: comparing `string?` with string, a region-carrying type argument to a generic called as a Def, a locally bound named function in a value position, omitting a field of a type with no zero value in a partial literal
- Diagnostics print other packages' names with their qualifier

### std

- `std/http/client` (new): an HTTP/1.1 client. `http.client.Request(url, method:, headers:, body:, cookies:, policy:)`, `Stream` for receiving the body in slices, and `Open` / `Session` / `Send` for reusing a connection. TLS 1.3 is the default (1.2 only with an explicit `dangerouslyAllowTls12`), and the certificate chain is always verified (there is no field that turns verification off). Trust anchors are the built-in Mozilla NSS store plus `Policy`'s `extraRoots` (`tls.ParseRoots`). Chains ending at a built-in anchor have the CA/B Forum Baseline Requirements leaf rules applied. Redirects (Authorization / Cookie are dropped when the origin changes), proxies (absolute URI for http, CONNECT for https — `ParseProxy`), and cookies as data that you read with `CookieValue` and put on the next request (there is no jar). Configuration is a single stateless `Policy` type
- `std/http/server`: `cookies []SetCookie` on responses. Omitted fields default to the safe side (Secure, HttpOnly, SameSite=Lax, Path=/); only fields spelled `dangerouslyAllowHttp` / `dangerouslyScriptReadable` relax them. Breaking the attribute rules (`__Host-` / `__Secure-` and others) panics
- `std/http/server`: gzip responses keep, per connection, a record of the most recent dynamic Huffman trees and reuse them without building a new tree when similar bodies follow (4 KB per connection; 0 B for connections that never compress). The compressed body is determined by the connection's sequence of requests (the same sequence gives the same bytes), and blocks that use the record are at most 1.03 times the size without it. `Gzip{fresh: true}` keeps no record (the path up to 0.6.7, determined by the body alone)
- `std/http/server`: for a route without a policy (`cache:`), `Dispatch` returns the handler's response as is (one copy fewer)
- `std/session` (new): versioned session tokens (sealed with HMAC-SHA256; the server keeps no session table). Verification has two stages, `Open` → `Subject` → `Check`; bumping the generation (on a password change, say) makes older tokens `Stale`. Read claims with `Who` / `Of` (a zero-valued `Claims` cannot be read as verified). The doc lists the threat model (what it defends against and what it does not)
- `std/crypto/password` (new): Argon2id, bcrypt and PBKDF2-HMAC-SHA256, with `Verify` / `NeedsRehash` over PHC strings. Costs are optional named arguments; when omitted, they are the minimums recommended by the OWASP Password Storage Cheat Sheet (Argon2id 19456 KiB, 2, 1 / bcrypt cost 10 / PBKDF2 600000 iterations). Defaults are revised only in std releases and recorded in this changelog. `Policy`'s `UseDefault` leaves both the scheme and the costs to the std version
- `std/crypto`: `RandIntn` (a uniform integer from cryptographic randomness)
- `std/uuid` (new): `NewV4`, `NewV7`, `Format` / `Parse`, `Equal`
- `std/time` (new): the wall-clock `Time` and the monotonic `Instant` are separate types (so measuring a deadline with a wall-clock difference is a type error). RFC 3339 / HTTP-date formatting and parsing, calendar fields (`Civil`), and a built-in IANA tzdata 2026f (`LoadZone`, `ToCivilIn` / `FromCivilIn`)
- `std/net`: name resolution (a stub resolver that does not use libc). `net.Dial` accepts host names (/etc/hosts, then DNS from /etc/resolv.conf)
- `std/url`: `FormatQuery` (round-trips with `ParseQuery`)
- `std/compress/flate` / `gzip`: a record of dynamic trees, `History`, with `EncodeHistory` / `EncodeWithHistory` (the output is determined by (data, level, the record's value))
- `std/binary`: `AppendWord` (appends the low k bytes of a value)
- `std/pool`: narrow raw accessors `LoadRaw16` / `StoreRaw16` / `LoadRaw32` / `StoreRaw32`
- The built-in tables of outside facts (the trust store, tzdata) share one shape: a generator script, a checking gate, and scheduled updates (GitHub Actions). Programs that do not use a table do not contain it (watched by the datadce gate)
- Error words are defined in docs/terms.md: `TooLong` (a value passed in exceeds a limit) and `TooLarge` (an amount accumulated while running exceeds a limit)

### Runtime

`SOBER_MDWE=0`, `SOBER_NET_FUSE=0` and `SOBER_TASK_WIN=0` below are switches for isolating a problem or temporarily falling back. We recommend leaving the defaults in place.

- At startup the process gives up executable memory (`PR_SET_MDWE` — Linux 6.6 and later). From then on it cannot create W+X pages or add execute permission to non-executable pages, so even a bug in the toolchain offers no path to code injection. Children started with `os.Run` do not inherit it. Set `SOBER_MDWE=0` to run alongside dynamic instrumentation (valgrind and the like)
- For plaintext keep-alive HTTP, sending a response and waiting for the next request are folded into one sleep (io_uring_enter per request ≈1.7 → ≈1.0). `SOBER_NET_FUSE=0` turns this off
- A connection task's first four region depths start from the pages at the end of the task's block (and move to the usual small slots on overflow). Fewer pages are touched per new connection, and page-table use drops from ≈8.8 to ≈2.1 KB per connection (local measurement). The limit of a single region stays exactly `region:`. Only programs with std/net's Serve build this window. `SOBER_TASK_WIN=0` turns it off
- Idle workers, when stealing and when re-checking before sleeping, read only the queues that may be non-empty (a bit set of per-queue marks). The per-request cache-line reads that grew with the worker count under low load are gone (local, W64: −4 to −4.7K cycles per request)

### Tools

- `sober` reads `sober.mod` at the build root (it is also part of the key for replaying check / build answers)
- Documentation: guides for web servers (docs/guide/web-server) and web clients (docs/guide/web-client), and conformance statements (docs/conformance — how std's protocols and cryptography conform to their standards; tables and numbers are generated from the tests and checked by the confsync gate)

### Fixes

- The `freeze` analysis treated the result of calling a locally bound lambda as a fresh value. `g := () => m; im := freeze(g()); m[0] = 9` passed both check and build and modified a frozen value (the formal model rejected it — a hole in the implementation only)
- Putting a mut container that is not an implicit freeze point (the result of a call) into an imm field was accepted by check and failed without a message in build. Both now reject it by name
- The hole that let a composite literal from another package alias a field with mutable contents and break std's immutability promises (see Breaking changes)
- Calling an optional function value without narrowing crashed the build output on nil (see Breaking changes)

### Performance

- HTTP — bench/httparena (our own yardstick: it uses HttpArena's load generator and request files but is not an official HttpArena result). On 16 vCPU GitHub Actions boxes, with 8 CPUs given to the server, alternating with v0.6.7 round by round in the same job (median of 5 rounds). The boxes came in two CPU generations (AMD EPYC 9V45 = Zen 5, 7763 = Zen 3), so only differences that went the same way on both are given as numbers:

  | Profile | Requests / s (vs v0.6.7) | CPU / request (vs v0.6.7) |
  |---|---|---|
  | json-comp | +12 to +13% | −11 to −12% |
  | json-comp-16k | +9 to +11% | −8 to −10% |
  | latency-1m | same (rate held) | — (p99 around 464 → 402 µs, better on both boxes) |
  | latency-10k | same (rate held) | — (p99 181 → 93 µs on 9V45, same on 7763) |
  | json-tls, 8gbit, latency-500k-8cpu | same | same |
  | baseline, pipelined, limited-conn, async | about the same (± a few % depending on the box generation) | — |

  - baseline, pipelined, limited-conn and async spread from −6% to +12% depending on the box: better on the Zen 5 box (9V45), a few % worse on the Zen 3 box (7763), too far apart to state as one number
  - The json-comp gain comes from deflate's record (see std) and from rewriting the compressor's core: symbol records, bit output, and 16-bit chain and hash tables. The record costs 4 KB per compressing connection; json-comp's max RSS is up 13–61 MB (depending on the connection count)
  - Kernel-side memory (cgroup pagetables, 9V45): baseline 30.8 → 8.9 MB, json-comp 47 → 9 MB, async 283 → 154 MB — a structural saving from the shallow region window of connection tasks (see Runtime)
  - No non-2xx responses in any profile

## v0.6.7 (2026-11-05)

A language-focused release. Sober now accepts plainly written recursive type declarations (forms like `type L struct { v int; next L? }` or `type Value union { Array { items []Value }; … }`), and `std/json` gained `json.Value` / `json.Tree`, which hold JSON values as an actual recursive tree. Floating point reached completion: string interpolation, constant-expression arithmetic, a handful of `std/math` functions, and better out-of-range literal diagnostics. The language also gained locally-bound lambdas and "mut parameters on function types," which let closures carry mutable state through an explicit parameter instead of capture. Narrowing (nil-checking) rules were made uniform across assignment and loop conditions. One miscompilation that predates 0.6.6 and two soundness gaps in `freeze` checking were fixed.

### Breaking changes

- `http.Stream`'s signature changed to `func(out mut Out, emit func(out mut Out, b []byte) error?) error?`. The destination's state (compressor, running totals, whether the response is chunked) now lives in the opaque `Out` value, which callers pass straight through to `emit` (replacing mutable capture by borrowed lambdas — see below)
- Borrowed lambdas (the `(p) => { … }` form) can no longer capture a `mut` binding (L1 removed). A closure that needs mutable state is now written as a function type with a `mut` parameter (`func(st mut S, …)`)
- `std/json`'s existing view type was renamed to `json.View` (and its variants follow suit). The name `Value` is now taken by the new recursive union type

### Language

- **Recursive type declarations are now accepted** (iso-recursive). Two forms: cycles through function types (S) and cycles through slice / map elements (D — including generic type arguments). Self-reference through an optional field (`next L?`) is also accepted now — internally it is represented as a single-cell box, but the declared type stays `L?` as written. Cycles that cannot produce a value at all (e.g. a union variant that holds itself by value directly, which would be infinitely large) are still rejected; the diagnostic now reads "infinite size" instead of the older wording
- Building a deep recursive value (e.g. a cons-list-like chain assembled as a function's return value) is now rewritten by the compiler to append into the eventual destination instead of copying the result up through every stack frame. This removes the per-node, depth-proportional copy: building a deep tree now takes time proportional to its size instead of size × depth, and working-set memory drops from quadratic to linear in depth (see Performance below)
- Floating point is now complete:
  - String interpolation `"${x}"` accepts `float` (joining `int` / `float` / `string` / `bool`)
  - Arithmetic and unary minus in constant expressions (e.g. `-1.5`) are folded at build time as typed IEEE 754 operations
  - `std/math` gained `Trunc`, `Floor`, `Ceil`, `Min`, `Max` (bit manipulation and comparison only — deterministic, no libm)
  - Out-of-range literals (integer overflow, or a float literal that rounds to ±Inf) now get a specific diagnostic naming the problem, instead of a generic grammar-mismatch message
- **Locally-bound lambdas**: `f := (n int) => n + k` is now accepted. Unlike a function value, this binding isn't a value you can pass around — it's inlined at every call site and every place it's passed to a function-type parameter, which lets it capture `mut` bindings with no limit on count. Using it as a value, passing it where a value is expected, `return` / `?` / an outer `break` inside its body, forward references, and simultaneous bindings are all rejected by name
- **Mut parameters on function types**: `func(st mut S, ev int)` is now accepted everywhere a function type can appear — named functions, anonymous function types (as values, struct fields, generic type arguments), borrowed parameters, higher-order parameters, and locally-bound lambdas. State is now explicitly owned by the caller and passed with `mut` at each call, which let us remove two earlier restrictions ("a function with a `mut` parameter cannot become a function value" and "a lambda's `mut` parameter only works inside a borrow window")
- **Narrowing rules were made uniform**: after a statement that writes to a narrowed `mut` variable (assignment, compound assignment, or passing it `mut` to a call), the name reverts to its original `T?` type. This is what makes a chain-walking loop like `while c != nil { s += c.v; c = c.next }` possible (writing to a *field* of a narrowed variable, `x.f = v`, is still a type error — the name reverts to `T?` at that statement; bind it to another name first if you need to write a field). A `while` loop's `x != nil` condition is now re-narrowed at the top of every iteration (previously `while` did not narrow at all)
- Fixed several check/build disagreements, including compound assignment into an element's field (`xs[i].f op= v`)

### Tooling

- `sober build --mem-report`: a developer tool that reports, per function, an upper bound on memory use (the high-water mark of logical bytes held in regions across a call) and an upper bound on stack frame size. Forms it cannot bound (recursion, external input, indirect calls, etc.) are named along with the reason

### std

- `std/json`: added `Value` (a recursive union holding an actual JSON value as a tree), `Tree`, and `Encode[json.Value]` / `Decode[json.Value]`. The existing view type was renamed to `View` (breaking change, see above)
- `std/math`: added `Trunc`, `Floor`, `Ceil`, `Min`, `Max`
- Added `rand.Float` (uniform over `[0, 1)` in 2^-53 steps) and `quick.Float` (a property-based-testing generator covering boundary values, small binary fractions, and arbitrary bit patterns)

### Fixes

- Fixed a miscompilation in the boundary-copy optimization (which moves a value from one place to another) on paths that read the source afterward — channel sends and `cell`'s `Set` / `Get`. Values containing nested slices or strings could end up corrupting the sender's value or the `cell`'s stored value after the fact (present since before 0.6.6)
- Fixed two gaps in `freeze` checking: ① the body of a locally-bound lambda was checked at its binding site rather than at each use site, which missed writes made through the lambda after a `freeze`; ② a call taking a function value as an argument did not account for that function possibly writing through its arguments. Both allowed code that could mutate a value after it had been frozen

### Performance

Linearized the construction of recursive values (local measurements, on a Zen 5 machine at hand):

- Rewrote deep recursive-value construction to append into the eventual destination instead of copying the result up through every stack frame. The gap against a hand-written equivalent (idiomgap) at depths 2 / 4 / 6 shrank from +35 / +71 / +108% instruction overhead to +11.0 / +10.8 / +10.5% (the remainder is a depth-independent constant — the per-node cost of runtime relocation)
- For a chain of depth `n` built by appending into the eventual destination: going from 90 to 900 links, working-set RSS dropped from 1.7 → 135 MB (quadratic, old) to 0.4 → 3.8 MB (linear)
- Fixed where the relocation working stack lived, cutting RSS for a loop that builds a cons chain from 158 MB to 3 MB at 100,000 nodes

## v0.6.6 (2026-11-03)

A performance release. The HTTP server's receive buffer ring is now consumed incrementally, which cuts CPU per request. TLS gets faster handshakes (RSA signing, x25519, SHA-256) and faster AES-GCM records, and deflate's lv6 gives up a few percent of compression ratio for speed. The language gains `@replaces` / `@doubles`, which swap a package for a double in a test build (build-time DI), and std/testing/cell, a place for fakes to keep state. `assert` now reports the user's line on failure and takes an optional label. Many disagreements between check and build were fixed.

### Language

- Swapping packages in test builds (build-time DI): a double is a directory of `_double.sober` files only, each with `@replaces("<target path>")` before its package clause. `@doubles("<double path>", …)` before the package clause of a test package's `_test.sober` makes every file in that test build that imports the target (other packages included) read the double instead. Production build and check never read `_double.sober`. The public names the double shares with the target are checked as a contract (function signatures, the types of shared fields, consts, `@errors` ⊆, the target's `@effects` declarations); a double with effects the real package doesn't have is rejected. `sober check <double directory>` checks only the contract.
- A failing `assert` now panics at the line where the user wrote the assert (it used to point inside std/testing). An optional label `assert(e, label)` is evaluated only on failure, and the heading reads `assert failed (<label>): <expr>`.
- An if / switch expression with no expected type whose arms are T and T? (`r := if c { 4 } else { q }`, a narrowed arm next to an unnarrowed one), or whose arm ends in nil, has type T?. An arm of nil merged with an error-label arm gives error?.
- Narrowing by nil checks on the right side of `&&` / `||` now works wherever the expression appears (the condition of an if with else, return, a binding, an assert), and in the bodies of `if A && x != nil { … } else { … }`.
- Assigning to a narrowed mut binding (`if x != nil { x = 5 }` and the like) is still rejected; the diagnostic now names the target, the position of the narrowing if, and the workaround (bind another name).
- `return` in the body of a yield-form for is officially accepted (the prohibition is removed from the documents — the implementation already accepted it).
- Values passed with `give:` must be channel endpoints (std/task Sender / Receiver); anything else is rejected by name (build used to accept it and the program failed at run time). Pass other values by capture.
- Fixed disagreements between check and build (in each case one of them used to reject):
  - adding or copying a value from an outer region into a local slice / map (an `append` element, a literal element), and the initial value of a struct with mut parts and `append` to its fields
  - the expected type now reaches the tail of a block with statements, the body of a lambda's block and switch arms (`{ g(); 44 }` in a `byte?` arm, `return string(b) catch nil`, …)
  - reading fields of generic structs and of a generic function's result
  - a pipe that drops multiple values into holes in order, `divmod(17, 5) |> add(_, _)`
  - a scope body that ends in panic (`task.Run((s) => { panic(Boom{}) })`)
  - a string used directly as a for source, `for c <- s`, is now rejected by name in check too (suggesting `for c <- bytes(s)`)
  - a form rejected only by an internal stage of build gets the same diagnostic as check, when check rejects it too

### Testing

- std/testing/cell (new): a place for fakes to record calls and written values. A `Cell[T]` is created only by a const declaration and read and written with `Get` / `Set` / `Update` (the effect is io). Only `_test.sober` and `_double.sober` may import it. std/quick empties it for each trial.
- `sober test --wiring`: reads the test build (without running it) and prints `<test package>: <target> <= <double>` for each double.
- Doubles are outside the instruments: `--cover` doesn't instrument double files and `--mutate` doesn't mutate them. A panic inside a double is printed with the double's real path.
- Power-assert value lines now appear for expressions with function-typed arguments, `mut` arguments and `catch`.

### Tools

- `sober watch` also watches the files the warmed tests read (`_test.sober`, doubles, and the targets read for contracts).
- Check cache fix: a function returning a plain `error` could miss invalidation when the type of an error payload in another package changed.

### Standard library

- std/crypto/aesgcm: `Open` / `OpenAt` now fold GHASH while decrypting and compare the tag at the end (they used to compare first, then decrypt). If the tag doesn't match, the plaintext written so far is zeroed with `crypto.Wipe` and `Auth` is returned (no plaintext reaches the caller).
- std/compress (deflate): lv6 (the default of `compress:`) is tuned toward speed (chain 128 → 64, nice 128 → 96, lazy threshold 12 → 10). The output bytes change. On JSON bodies the output is 1.6–2.6% larger than zlib's lv6 (it was within 1%); use lv7–9 when ratio matters more. lv4 / 5 / 7–9 are unchanged.
- std/crypto/sha256: on CPUs with SHA-NI, compression uses those instructions (Sum256 of 1 MiB: 34.9 → 2.04 cycles / B, local Zen 5). Other CPUs use the previous code.

### Runtime

- The receive buffer ring is consumed incrementally (IOU_PBUF_RING_INC — Linux 6.12 or later): 16 KiB buffers are shared in pieces by all of a worker's connections. The path where, with many connections, the ring ran empty and receives kept falling back to read(2) is gone. The rings total at most about 16 MiB across workers. Kernels before 6.12 use the previous fixed-slot ring.
- The io_uring ring fd is registered (Linux 5.18 or later), and connection sends go through a fixed file table (4,096 slots per ring), saving a file reference get / put per SQE. Connections beyond the slots use their plain fd.
- The TCB and stack of the tasks likely to run next are prefetched (this helps when the run queue is deep under saturation — locally with 12 workers, async at 16,000 connections: −18 to −20% cycles per request). Only candidates that have waited at least 2^22 TSC ticks (≈1.4 ms) in the run queue are prefetched; the check uses the push time kept in the run-queue slot, so it does not read the candidate's TCB. The TCB of the task about to run is always prefetched. The TCB of a task woken by a sleep's expiry is prefetched too.
- Run order, the wait bound D and every observable value are unchanged.

### Performance

- HTTP — measured on bench/httparena, our own harness rather than an official HttpArena result. It uses the HttpArena load generators and request files on a 16-vCPU GitHub Actions runner (AMD EPYC 9V74), with 8 CPUs for the server; v0.6.6, v0.6.5 and Go's net/http ran alternately round by round in the same job (median of 5 rounds):

  | Test | Requests/s (vs v0.6.5) | CPU/request (vs v0.6.5) | Requests/s vs Go, v0.6.5 | Requests/s vs Go, v0.6.6 |
  |---|---|---|---|---|
  | baseline | +9.2% | −8.7% | 2.76× | 3.02× |
  | pipelined | −1.9% | +2.2% | 12.6× | 12.4× |
  | limited-conn * | −4.8% | +4.6% | 2.47× | — |
  | json | +9.0% | −8.5% | 3.03× | 3.31× |
  | json-comp | +19.7% | −16.4% | 1.66× | 1.98× |
  | json-comp-16k | +17.0% | −14.6% | 1.58× | 1.85× |
  | json-tls | +29.8% | −23.2% | 2.19× | 2.85× |
  | 8gbit | +0.8% | −8.5% | 0.99× | 1.00× |
  | async | +3.7% | −5.0% | 1.82× | 1.89× |

  \* The limited-conn row (a new connection for every few requests) is from a separate run after the prefetch fix (see Runtime above — candidates that are still warm are not prefetched), on the same runner type and alternating with v0.6.5 in the same job. Same-runner comparisons of this test move by ±2.5–3% from run to run; depending on the CPU and the run it lands within −5% to +3% of v0.6.5 (EPYC 9V74 −4.8%, 9V45 −2.5% to even, Xeon even). In the same run, baseline was +9.6% and async +4.2%. The ratio to Go was not measured in that run.

  - 8gbit is bandwidth-bound, so read it as CPU per request. The latency tests (fixed rate) held their rate in both versions, with CPU per request −0.1 to −2.2%.
  - No non-2xx responses in any test.
- TLS handshakes: RSA signing's window table lookup and Montgomery squaring, x25519 field multiplication and SHA-256 are now instruction blocks. Server user cycles per handshake 4.61 → 3.20 M (−31% — local Zen 5, one worker).
- AES-GCM: GHASH folds 8 blocks per reduction, and CTR and GHASH run in one stitched pass (GHASH uses Karatsuba). The key table and the per-record state are separate, removing a 384-byte copy per record. 16 KiB records: Seal 1.08 → 0.63 and Open 1.09 → 0.64 cycles / B; 64-byte records: instructions −51% for Seal and −47% for Open (local Zen 5).
- Compiler: keeps the hot path of bounds checks on the fall-through side of the branch (copies on edges to cold blocks move to the end of the function), extends inlining of tiny leaf functions into inlined bodies, folds comparisons of a value with itself, and more. Locally: json-comp server cycles per request −6.6% (8 layouts × 3 rounds); sequential routing −7.7%, jsonapi −1.7%.
- Sequential benchmarks against the Go twins (CPU time — task-clock — as the median of per-round paired ratios over 5 rounds; the range is the min–max of the per-round ratios; 16-vCPU GitHub Actions runner (AMD EPYC 9V74), pinned to one core):

  | Benchmark | Sober / Go | Range |
  |---|---:|---|
  | binary-trees (18) | 0.37× | 0.36–0.38 |
  | k-nucleotide | 0.37× | 0.36–0.38 |
  | 1BRC (10M rows) | 0.55× | 0.54–0.56 |
  | reverse-complement | 0.63× | 0.62–0.63 |
  | fasta (2.5M) | 0.64× | 0.63–0.64 |
  | jsonapi (100k) | 0.74× | 0.74–0.76 |
  | n-body (5M) | 0.81× | 0.81–0.82 |
  | logagg (500k) | 0.96× | 0.94–0.98 |
  | fannkuch-redux (11) | 0.97× | 0.97–0.98 |
  | mandelbrot (4000) | 0.98× | 0.98–0.98 |
  | spectral-norm (2000) | 1.00× | 0.99–1.02 |
  | routing (500k) | 1.15× | 1.15–1.22 |

  The previous official run (2026-10-25) was on an AMD EPYC 9V45; the CPU models differ, so the two can't be compared side by side.

## v0.6.5 (2026-10-31)

A testing release. It adds four verification tools — property-based testing with std/quick, `sober fuzz`, `sober test --cover` (coverage) and `sober test --mutate` (mutation testing) — with a guide on writing tests. `sober check` / `sober build` / `sober test` now remember the answer to a query and return it when the same query comes again, and `sober watch` warms build and tests in the background after each save. The CLI is now declared as a table (the new std/cli), and usage errors exit with code 2 (**breaking change** — `-run` → `--run` and others).

### Breaking changes

- Long CLI flags start with `--`: `sober test -run <prefix>` becomes `sober test --run <prefix>` (a long name with a single dash is an unknown-flag error that suggests the close spelling). Command-line usage errors (unknown flag, missing value, combinations that don't go together) exit with code 2 (was 1).
- Assigning multiple values to existing names (`a, b = f()`, `_, b = f()`, `s.x, b = f()`) is rejected (build used to accept it, and check failed with an internal error). Bind new names (`a, b := f()`) or discard all of them (`_, _ = f()`). Parallel assignment with several right-hand values (`a, b = b, a`) is unchanged.
- The build cache is on by default (see Tools). Set `SOBER_BUILD_CACHE=0` where you don't want a cache directory created.

### Language

- Composite consts: a top-level `const` can hold a string, a float (including negative), true / false, a struct (partial literal), an imm slice, and nestings of these (int consts still fold; the others are built at each point of reference). Leaves are int const expressions, closed lambdas, references to named functions, references to other consts, and nil in a field's value position.
- A named function type from another package can now appear in a function's results and parameters, in struct fields and as a generic type argument (check used to fail with UnknownName and build with UndefinedType).
- Type rejections from `sober check` carry a position: `sober: type error at <path>:<line>:<col>` (the verdict JSON is unchanged).

### Testing (the four verification tools)

- std/quick — property-based testing: draw values from a choice source (`quick.Int` / `Bool` / `Pick` / `Elem` / `Bytes` / `String` / `Runes` / `Slice`), and `quick.Check` calls the property once per trial. When it turns false, the sequence of choices is shrunk to a minimal counterexample, which is printed. The seed comes from the test's name, so the same code gives the same trials and the same counterexample on every run. In `*_test.sober`, a counterexample where the property's last expression is false is printed in the same form as `assert` (with the values of subexpressions).
- `sober fuzz <package> --run TestXxx`: keeps running a test's `quick.Check` until a deadline (`--time`). A false property, a panic or a hang (`--hang`) is shrunk, reported and written as a choice sequence under `<package>/testdata/fuzz/` — which `sober test` replays first. It is coverage-guided by default (choice sequences of trials that opened a new branch are mutated and reused — on a local example, a nested 4-byte magic value was found 0/10 times in 14 million trials without guidance and 10/10 times in 90 thousand trials with it). `--sched` also varies the std/task schedule per trial.
- `sober test --cover`: counts the branches of the tested package (function bodies, both sides of an if, each switch case, loop bodies, the right side of `&&` / `||`, catch arms — "arm" in the output) by whether any test passed through them, and lists unreached branches in position order. `--cover-out` writes text or LCOV.
- `sober test --mutate`: builds one test binary with mutants woven into the tested package (comparison boundaries and negation, swapped arithmetic and bit operators, `&&` ↔ `||`, removal of `!`, fixed conditions, deleted statements), then for each mutant runs only the tests that reach it, in parallel, and counts killed / survived / unreached. `--mutate-out` writes one line per mutant; `<package>/testdata/mutate.ignore` excludes equivalent mutants.
- Replaying test results: `sober test` remembers the output of a package whose tests all passed, and returns it without building or running when none of the sources, testdata or environment variables the tests read have changed (4–15 ms locally). `--fresh` always runs.

### Tools

- Replaying answers: `sober check` / `sober build` remember the answer to a query and return it when the same query comes again (the contents of the files read, the list of .sober files in the directory, @embed inputs and the relevant environment variables all equal). `sober check` of the compiler itself: 4.4 s cold → 0.05 s.
- Per-function check cache (on by default — `SOBER_CHECK_CACHE=0` turns it off) and build cache (on by default — `SOBER_BUILD_CACHE=0`): after an edit only the changed functions and packages are checked and rebuilt. The store lives outside the worktree and is shared by several worktrees; `sober cache info` / `sober cache gc`.
- `sober watch`: about 0.05 s from save to the check answer. After an accepted round it warms build and tests in the background (`nice 19`, a quarter of the workers), so a plain `sober build` / `sober test` typed next hits from the first time (build 0.27 s locally). It waits until edits have been quiet for 200 ms before a round (`SOBER_WATCH_QUIET`).
- The build splits lower into function groups and runs them in parallel (on by default with 2 or more workers — byte-identical output).
- `sober doc --cli`: the CLI reference as Markdown, from the executable itself (docs/cli/sober.md is its output).
- `sober outline <file>`: the declarations of a source file and their line ranges (text / json).
- `sober --help` / `<command> --help` / `--version` come from std/cli (80 columns).

### Standard library

- std/cli (new): write a CLI as a const table of flags, positional arguments, environment variables and subcommands; `cli.Main` parses, prints usage, diagnoses misuse (exit 2) and handles `--help`.
- std/env (new): declare environment variables in a const table; `env.Load` reads and checks all of them once at startup (Missing, BadValue, InvalidUtf8).
- std/quick (new): see Testing above.
- std/os: `RunTo` (a child's stdout / stderr into files), `AppendFile`, `Remove` / `RemoveDir`.
- std/table: `Read`.
- std/task: `task.Run(…, backlog: K)` (see Runtime); `task.Ledger()` gains `backlog` / `backlogYield`.
- std/net: `net.Serve(…, backlog: K)`.

### Runtime

- A bound on unstarted children: of the children a task spawns, at most 255 per worker wait without having started. Beyond that the spawning task yields and the child runs right away (values and output are unchanged). In a loop that keeps spawning (the accept shape), peak RSS no longer grows when the spawner outpaces the workers because of CPU contention (locally, 2 million spawns on 4 cores shared with busy loops: 47–77 MB → 1.7 MB). `task.Run(…, backlog: K)` / `net.Serve(…, backlog: K)` lower it to 1–255, and child tasks inherit it. Observe it with `task.Ledger().backlog` (unstarted now) and `backlogYield` (times the spawner yielded).
- Fixed three bugs when a child task looked up a frozen map: a write to address 0, `task.Map` results silently becoming 0, and rebuilding the index on every by-value pass until the region ran out.
- Fixed a rare ETXTBSY (Text file busy) when running an executable right after writing it (programs using std/task now write files with a synchronous write).

### Documentation

- A guide to writing tests (docs/guide/testing.md / testing.ja.md): on a small example, from assert to std/quick, `--cover` / `--mutate` and `sober fuzz`. All output is real.
- A guide to abstraction (docs/guide/abstraction.md / abstraction.ja.md): instead of interfaces — named function types and closures, structs of function fields (dictionaries), unions with type-pattern switch, and a table for readers coming from other languages.
- A guide to environment variables (docs/guide/env.md / env.ja.md): the variables the compiler, the runtime and std read.
- Terms: the Japanese documents now use the common names for testing terms (プロパティ, シュリンク, ミュータント, 分岐, シード, ジェネレータ) and エフェクト for effect.

## v0.6.4 (2026-10-26)

A release that moves accept onto every worker. `net.Serve` now holds one listener per worker on the same address, and each worker accepts on its own listener and runs the connection itself. For that, `net.Listen` now sets SO_REUSEPORT (a change in behavior — see Standard library and the security guide). The language gains optional anonymous function-typed parameters, and `http.ServeFlushed` is folded into `http.ServeWith(…, put:)` (**breaking change**). The runtime also gains a flight recorder (off by default) that keeps what it was doing when something fails.

### Breaking changes

- `http.ServeFlushed` is removed. Write `http.ServeWith(recv, send, route, …, put: (b) => tls.Put(c, b))` instead (see the optional parameters under Language). Calls to `ServeWith` / `ServeConn` that don't pass put compile to the same code as before.
- `net.Listen` sets SO_REUSEPORT. Another process running as the same uid can bind the same address, and the kernel splits incoming connections between them. **A second start on the same address no longer fails with EADDRINUSE; it silently receives part of the connections.** Processes running as a different uid cannot bind. If you detected a double start by the bind failing, switch to another mechanism (a pid file, systemd's single-instance units, etc.).

### Language

- Optional anonymous function-typed parameters `p (func(…) R)?`, allowed only on the parameters of a func declaration. Callers may pass nil, omit it, or pass a lambda, a function name, or the same kind of parameter of the enclosing function. In the body, p may be called only inside an `if p != nil { … }` branch (storing, returning or binding it is rejected). Whether it is present is decided per call site from the source, and a call site that doesn't pass it compiles to the same code as a function without the parameter. A bare `func(…) R?` is rejected because it reads as a function with an optional result; the diagnostic points to the parenthesized form. To store an optional function, use an option of a named function type, `F?`.

### Performance

- HTTP — measured on bench/httparena, our own harness rather than an official HttpArena result. It uses the HttpArena load generators and request files on a 64-vCPU GitHub Actions runner, with 32 server cores, and compares against Go's net/http. Sober / Go ratios, against the v0.6.3 run:

  | Test | v0.6.3 | v0.6.4 |
  |---|---|---|
  | baseline | 3.2× | 3.5× |
  | pipelined | 15.9× | 15.7× |
  | limited-conn | 9.2× | 11.1× |
  | json | 3.4× | 3.6× |
  | json-comp | 1.8× | 1.8× |
  | json-comp-16k | 1.7× | 1.6× |
  | json-tls | 2.8× | 2.8× |
  | async | 2.4× | 2.3× |

  The v0.6.3 run used an AMD EPYC 9V45 (Zen 5) and the v0.6.4 run an EPYC 9V74 (Zen 4); the CPU model alone moves the ratios by a few percent (limited-conn in particular comes out higher on the 9V74).

  - latency-1m holds its target rate, and p99 went from 0.21 ms to 0.14 ms.
  - No non-2xx responses in any test.
- Accept on every worker: a single dedicated worker used to accept and hand connections to the workers, which capped loads that open and close connections at a high rate. Now `net.Serve` adds one listener per worker on the same address, and worker k puts each connection it accepts straight onto its own run queue (no hand-off wake-up). The kernel's 4-tuple hash spreads the connections. Locally with 12 workers and 4096 connections (15 s, alternating runs):
  - reconnecting on every request: +0.6% requests per second, p99 104–109 → 52–76 ms, p99.9 207–239 → 143–156 ms
  - keep-alive: +1.6–2.2% requests per second
  - in a build with measurement instrumentation (a heavy runtime cost per connection — not a number for user builds), reconnecting on every request gets about 3× the requests per second (114–138K → 383–425K)

  There is no dedicated accept worker any more, so a Serve program runs exactly as many threads as workers. Under saturation, the first request of connections that arrive all at once may wait close to the wait bound D (100 ms by default); the wait stays bounded by D.
- The run queue is now a per-worker array ring (4096 slots; overflow goes to the previous linked list). Pushing and popping no longer write to other tasks' TCBs, and the wait bound D under saturation is kept more precisely. Locally with keep-alive at 4096 connections, the longest wait from becoming runnable to running went from 113.7 to 103.0 ms, and tasks that waited longer than 100 ms went from 1,969 to 14. CPU per request without saturation is unchanged.
- Worker CPU pinning: in a Serve program, when the number of workers is at most the number of allowed CPUs (always true when the worker count is derived from the CPU affinity and cgroup, which is the default), each worker is pinned to one allowed CPU. Runnable workers no longer pile up on one CPU waiting for a time slice. Programs that don't use Serve (the compiler included) are not pinned. `SOBER_PIN=0` turns pinning off.
- False sharing fix: before sleeping, a worker reads every worker's run-queue state, and that cache line also held words the owner writes every round. They now live on a line only the owner touches. Locally with 12 workers: 0.4–2.4% less CPU per request on a scaled-down latency-1m, and +2.4% requests per second on keep-alive at 4096 connections.
- Writing JSON strings: `json.quote` scans for the stretch that needs no escaping 16 bytes at a time (SSE2; short strings use two overlapping loads), and a string that needs no escaping at all is appended together with its quotes in one step. Locally with 12 workers and 4096 connections: 6.9% fewer cycles per request on json and 2.8% on json-comp.

### Standard library

- `builder.PushBetween(b, open, xs, close)`: appends xs between open and close (the same result as `Push(b, open)`, `PushAll(b, xs)`, `Push(b, close)`, with one capacity check).
- `http.ServeWith` gains an optional `put:`. When given, the responses for one received chunk are queued with put, and only streamed responses are sent with send (meant for TLS connections — replaces v0.6.3's `http.ServeFlushed`).
- `net.Listen` / `net.Serve`: see Breaking changes and Performance above (SO_REUSEPORT, accept on every worker).

### Runtime

- Flight recorder (`SOBER_FLIGHT=<path>`, off by default): the runtime writes events — accept, spawn, run, fd waits and wake-ups, the requested and actual lengths of sends and receives, close, sleep, task end, panic — as fixed-size records into a ring per worker. The rings live in a shared mapping of <path>, so the file survives a panic, an external kill or a hang, and is removed on normal exit. Read it with `scripts/flight.ts` (`--conn <port>` for one connection's lifetime, `--around` for the events near a time, `--anomaly` to find anomalies). Off, it costs +0.17% instructions; on, +3.3% cycles.

### Testing

- Development mutant `--rt-mutant=30` (chaos): injects spurious EAGAIN and short writes / reads into sends, receives and accepts on the epoll path, and shrinks the event buffer and adds sched_yield around sleeping (seed `SOBER_CHAOS_SEED`). Normal builds compile to the same code.
- `scripts/httpprobe.sh` and the httpprobe workflow: a net for httpcheck failures that show up only rarely. It alternates normal and chaos runs of the single-worker configuration for as long as time allows, and keeps the flight recording and the client's failure reason (cause, local port, time) of any failed run.

### Documentation

- The security guide (`docs/guide/security.md`, Japanese original `security.ja.md`) adds port sharing with processes of the same uid (a property of SO_REUSEPORT) to what it does not protect against.

## v0.6.3 (2026-10-25)

A performance release. Servers with many connections now take io_uring completions in small steps, which removes the many-connection cliff, and a task that becomes runnable under saturated load now waits at most a bounded time. Memory per request and per connection is lower, and TLS sends and compression encoding are faster. Public std functions now carry `@effects` declarations, and the runtime's depth invariant is always checked.

### Performance

- HTTP — measured on bench/httparena, our own harness rather than an official HttpArena result. It uses the HttpArena load generators and request files on a 64-vCPU GitHub Actions runner, with 32 server cores, and compares against Go's net/http. Sober / Go ratios, against the v0.6.1 run:

  | Test | v0.6.1 | v0.6.3 |
  |---|---|---|
  | baseline | 3.0× | 3.2× |
  | pipelined | 16× | 15.9× |
  | limited-conn | 7.2× | 9.2× |
  | json | 3.1× | 3.4× |
  | json-tls | 2.3× | 2.8× |
  | json-comp | 1.3× | 1.8× |
  | async | 1.9× | 2.4× |

  - latency-500k-8cpu and latency-1m hold their target rates (p99 0.37 ms / 0.21 ms).
  - No non-2xx responses in any test.
- Taking completions (the net ring): the runtime used to enter io_uring only when it ran out of runnable tasks, and then took all completions at once. With many connections each batch grew deep and the working set spilled out of the cache. Now, once 8 SQEs are waiting to be submitted, a worker submits, takes completions and fires expired timers without sleeping, and runs the woken tasks first while they are hot. On its own that would let old wake-ups sink under saturated load, leaving some connections unserved for seconds, so **a task that becomes runnable now runs within a wait bound D even under saturation** (default 100 ms — `maxWait:` below), picked one at a time from the bottom. Locally with 12 workers, with every connection served within D:
  - keep-alive at 4096 connections: 2.3× fewer cycles per request (the 2.5× cliff against 256 connections is gone), and 17% more requests per second than the fair variant without hot-first completions
  - async at 24k connections: 7–9% less CPU per request
  - Under saturation, p99 ≈ D (100 ms by default) is by design: every connection runs within D (recently active connections run while hot, and connections whose wait reaches D are picked up). Without saturation, the bookkeeping for the bound costs about 3% CPU per request.
- Memory:
  - A function whose region allocations all flow into its return value no longer enters a region of its own; it allocates straight into the caller's. This removes region depths per request, including std/http's Dispatch. async at 24k connections: VmHWM −21 MB (−5%).
  - The per-worker cap on spare small slots and the slot count of the receive buffer ring (PBUF_RING) are now divided by the number of workers, so spares no longer grow with the worker count. async at 24k connections: VmHWM about −20 MB with 12 workers, about −44 MB with 24. The smaller ring also stays hot: 64 KiB POST echo uses 11% fewer cycles.
  - A task that parks now releases its unused deeper region slots and takes them back when it wakes, so a connection waiting on a send no longer holds empty slots. async at 24k connections: 11% fewer cycles per request and 19% less RSS; json-tls at 4096 connections: 4% fewer cycles per request.
- TLS:
  - Sending now has two steps: `tls.Put` encrypts into a record batch and `tls.Flush` sends it (`tls.Send` is still Put + Flush). The receive side of `tls.Recv` flushes after handing out each received chunk. A connection waiting on a send no longer holds its response's working memory: json-tls at 4096 connections uses 23% less memory per active connection, 9% fewer cycles per request, and serves 7% more requests per second.
  - The sending key schedule is expanded once per connection instead of being copied per record, and AES-GCM keeps one working area per record (the tag is computed inside the AES block). About 4% fewer cycles per request on json-tls.
- Compression (flate / gzip):
  - At levels 4–6 (including level 6, the default of `http.Gzip{}`), positions inside long matches are no longer added to the hash chains. Level 6 encodes JSON bodies 24–29% faster, and a json-comp-style server answers 23% more requests locally. In exchange the output is slightly larger (about +1% on JSON bodies, about +10% on inputs made mostly of short matches). Pick level 7 or higher to keep the previous search and ratio.
  - Match lengths are compared 16 bytes at a time (SSE2). Encoding JSON bodies is 6–9% faster (levels 3–9), and the json-comp server uses 5.9% fewer cycles per request.
  - Fixed costs per encode and per block are lower: the code tables are no longer rebuilt each time, and the sort that assigns code lengths counts frequencies instead of inserting. 8–13% fewer instructions per encode and 7.5–8.4% fewer cycles per request on the json-comp server. The output bytes are unchanged.
- x86 optimizing backend: `/` and `%` by a non-power-of-two constant become a multiplication, and short memory copies (32 bytes or less) use two overlapping loads and stores. Writing JSON numbers and building responses get faster: 4–5% fewer cycles per request on json / json-tls at 256 connections.
- `net.Listen` sets TCP_NODELAY on the listener, and accepted connections inherit it, so small responses are not held back by Nagle's algorithm.

### Standard library

- Every public std function with a body now has an `@effects` declaration (also shown in `docs/std`). The declarations are checked against the derivation when stage2 is built.
- `net.Serve(…, maxWait:)` / `tls.Serve(…, maxWait:)` declare the wait bound D under saturation (default 100 ms). A connection's task and its children run within D of becoming runnable. When tasks with different D share a worker, the bound is the largest among them. It has no effect without saturation.
- `task.Ledger()` gains `maxWait` (the longest wait from becoming runnable to running, in ns; reading resets it to 0) and `aged` (how many times the bound kicked in — a sign of saturation). In operation: a growing `aged` means saturation; a `maxWait` far above D means something is wrong.
- `http.ServeFlushed`: ServeWith with two-step sending — the responses for one received chunk are queued with put and sent together (meant for TLS connections). See `tls.Put` / `tls.Flush` above.
- `binary.MatchLen(b, i, j, n)`: the length of the common prefix of b[i:i+n] and b[j:j+n]. The analyzer rejects secret values as arguments (the comparison takes variable time).
- `builder.PushWord(b, w, k)`: appends the low k bytes of w, lowest first (the same result as `Push` and `w >>= 8` repeated k times).

### Tools

- `sober fix --effects --std <dir>` reads the embedded std and writes the derived `@effects` onto the public functions that need one (for std maintenance).

### Runtime

- The runtime's depth invariant (a task never skips a depth when it enters a region) is now always checked. A hole of the kind fixed in v0.6.2 becomes a defined death — `panic: RegionDepthSkipped{} (runtime invariant broken in rt.slot_new — please report)` with exit code 81 — instead of silently wrong values. The cost is within measurement noise.

### Documentation

- Security guide (`docs/guide/security.md`, Japanese original `security.ja.md`): what the language and std prevent, what they don't, and what is left to you, in 12 sections. It opens with a quick table of three outcomes (cannot happen / becomes a defined death / remains) and a real-world vulnerability (an out-of-bounds write in Node.js's Brotli decompression) worked through in Sober. Code examples are the real files under `examples/security_*`.
- The benchmark numbers and charts in the public README were re-measured on a 16-vCPU GitHub Actions runner (AMD EPYC 9V45). The measure changed from local cycles to CPU time (task-clock — the median of per-round paired ratios). Across two runs of the same tree, 21 of the 26 ratios stayed within ±3% and every win / tie / loss call matched. 1BRC, binary-trees and logagg move by up to ±10% from day to day, and external sort and k-nucleotide against Rust by ±3–4%; `bench/README.md` notes this.

## v0.6.2 (2026-10-23)

A hotfix for v0.6.1, together with the first part of function effects in the analyzer.

### Language

- Function effects `@effects` (checked by `sober check` — build acceptance is unchanged):
  - The analyzer derives each function's effects from what it calls: `block` (may wait — task waits, channel operations), `io` (talks to the outside of the process), `panic` (an explicit `panic(…)`) and `nondet` (values that vary even with fixed input — time, timing).
  - A declaration is a claim about the derivation: prefix a function with `@effects(io)` / `@effects(!block)`, or suffix a named function type with `type F func(…) R @effects(…)`. A list is either all positive or all negated; `@effects()` means no effects.
  - A derived effect outside the declaration is rejected at the declaration, naming the first call that brings it in. Values of a named function type are checked against its contract.
  - Declarations are optional for now.
- `sober check <entry> --effects-dump` prints the derived effects.

### Tools

- `sober fix [--effects] [--errors] <entry>` writes the derived `@effects` / `@errors` declarations onto public functions that have none, and narrows word-only lists that are wider than the derivation. Negated lists, lists naming function types, internal functions and declarations that the derivation exceeds are left alone.

### Analyzer

- The lease-window performance lint now uses the derived effects (`block`) instead of its own check. It also sees waits through function values, so the set of warnings can change.

### Fixes

- Fixed memory corruption in programs that use std/task with two or more workers and io_uring available (the default on a multi-core host, unless seccomp blocks io_uring as Docker's default profile does): when a task other than `main` called `io.ReadFile` and the read had to wait, the runtime could release regions that were still in use, and two tasks could end up sharing the same memory. The symptom was silently wrong values or unexpected panics. The bug came in with v0.6.1.

### Testing

- New gate `scripts/nextgen.sh`: builds the compiler with the current runtime (with a runtime invariant check) and runs its own parallel build and check with 1, 2 and 8 workers, so runtime changes are exercised by the compiler itself before they reach a bootstrap step.

## v0.6.1 (2026-10-23)

A follow-up to the Web release.

- The HTTP layer now covers:
  - static files and conditional GET
  - chunked responses and SSE
  - multipart forms
  - compressed streams
- std gains encoding and decoding building blocks.
- The analyzer gets the first three parts of the effect surface:
  - `@errors` on function types
  - secret-value flow (`@secret`)
  - credential-derived responses meeting shared caches
- Servers with many connections use less memory and address space; the 48k-connection death is gone.

### Language

- Type aliases `type A = B`: A is another name for B and is interchangeable with it everywhere — assignment, type arguments, closures and leases.
  - The right-hand side must be a single declared type name (`N` / `ref.N`). Builtin types, composite types and instantiated generics are not allowed.
  - An alias of a generic type takes its type arguments at the use site (`type Box = lib.Box` → `Box[int]`).
  - Package-sensitive rules (field writes, sealed types, …) follow the declaration the alias points to.
- Borrowed closures may capture mut bindings: a lambda in a borrow position of a function-value call (`st((p) => …)`) can capture a mut local or mut parameter.
  - The capture is the binding itself, not a copy, and lasts only for the duration of the call.
  - The borrowed lambdas of one call capture at most one mut binding in total.
  - Closures in value positions, which can escape, are still rejected.
- `@errors` can follow a named function type: `type Stream func(…) error? @errors(emit, io.NotFound, …)`.
  - A lambda that becomes a value of that type is rejected if it fails with a label outside the declaration.
  - Calls through such values take their failure set from the declaration.
- `@exhaustive`: a switch inside an annotated function must name every member of the subject's closed set (all variants of a union, the error labels of one package, or the typed consts of a named scalar). Missing cases are reported by name. This is a check-only rule.
- Typed constants: `const OK = Status(200)` has type `Status`.
- `@secret` (check only — what `build` accepts does not change): declare parameters, struct fields or consts as secret sources, and the analyzer rejects secret values that reach a branch condition, an index or a division.
  - The key material in std/crypto and std/tls is marked.
  - A gate (ctcheck) checks that the generated machine code has no secret-dependent branches, and statistical timing tests (dudect) also run.
- Origin check (check only): rejects code where credential-derived values (`http.Authorization` / `http.Cookie` and values built from them) meet a response that a shared cache may store.
- A function without a mut parameter that returns a mut value (a type containing a mut slice or map) is now rejected by `build` with the same message as `check`. Previously only `build` accepted it.
- Zero values of `io.Root`, `net.Listener`, `net.Conn` and `tls.Conn` (such as `io.Root{}`) are rejected. Previously they could forge a handle to fd 0.
- A leading `@errors` on a non-function declaration (type / const) is now a syntax error. It used to be silently ignored.

### Standard library

- net / tls: `net.Serve` / `tls.Serve` take `region:`, a per-region limit for connection tasks (default 128 MiB).
  - A connection task that exceeds it dies alone; Serve absorbs the death, which counts as died in `task.Ledger()`.
  - Address space reserved per connection drops to a quarter. The `RegionExceeded{cause: va_exhausted}` death at 48k concurrent connections is gone (see Fixes).
- http — static files: `http.Static(prefix, root, precompressed:, cache:)`.
  - It never leaves `root`; the kernel guarantees this (see io below).
  - `precompressed:` picks `.br` / `.gz` variants by Accept-Encoding and serves them as is.
  - Weak ETags, Last-Modified, and preconditions (If-Match / If-None-Match / If-Modified-Since / If-Unmodified-Since → 304 / 412).
- http — cache policy: `Response.cache` / `Route.cache`, of type `http.Cache` (`Revalidate` / `Fresh{maxAge, immutable}` / `Private{maxAge}` / `NoStore`). Responses without a policy get `Cache-Control: private`.
- http — response framing: a stream response of unknown length (`Response.length` is now `int?`; nil means unknown) is sent with `Transfer-Encoding: chunked` over HTTP/1.1. HTTP/1.0 responses are delimited by closing the connection (`Connection: close`).
- http — compressed streams: `Response{stream:}` is now subject to `compress:`. Clients that accept gzip get gzip chunks; others get plain chunks with `Vary`.
- http — SSE: `http.Event` / `http.FormatEvent`.
  - Newlines in data are split into separate `data:` lines.
  - Newlines in event or id panic (`BadEvent`).
  - `text/event-stream` is never compressed.
- http — also new:
  - `http.Multipart(r)` (multipart/form-data, RFC 7578)
  - `http.Authorization(r)` and `http.Cookie(r, name)`
  - the `http.StatusCode` type with typed consts (`http.OK`, …)
- io: `io.OpenRoot` / `io.CloseRoot` / `io.OpenUnder` use openat2 with RESOLVE_BENEATH, so the kernel rejects `..`, absolute paths and symlinks that point outside. Also new: `io.Stat` (size, modTime, kind).
- compress: `flate.Decode` / `gzip.Decode`, with `maxSize:` against decompression bombs.
- base64 (new): standard and URL-safe alphabets, strict decoding.
- url (new): `Escape` / `Unescape` / `ParseQuery`.
- strings: `Split` / `Fields` / `TrimSpace` / `TrimSuffix` / `ToLower` / `ToUpper` / `EqualFold` / `Replace` / `LastIndex`. Signatures match Go; whitespace and case are ASCII only.
- convert: `ParseBool` / `FormatBool`.
- crypto: `SealTo` takes a positional `tail` (plaintext = pt ‖ tail — aesgcm / chacha20poly1305), which saves one copy.
- When running as a container's init (PID 1), SIGTERM / SIGINT now stop the program with exit 143 / 130. Previously it was SIGKILLed after the `docker stop` / `podman stop` grace period. No tini / `--init` needed.

### Breaking changes

- `http.Response.status` and `http.Status(code)` are `http.StatusCode`. Integer literals still work.
- `http.Response.length` is `int?` (nil means unknown length → chunked).
- `SealTo(…)` in crypto takes a trailing `tail` (`[]byte{}` if none).
- Setting `Cache-Control`, `CDN-Cache-Control`, `Surrogate-Control`, `ETag` or `Last-Modified` as custom headers panics (`BadHeader`). Use `cache:` for the policy; `http.Static` sets ETag / Last-Modified.
- `http.Header(r, …)` returns nil for `Authorization`, `Proxy-Authorization` and `Cookie`. Use `http.Authorization` / `http.Cookie`.
- Responses without a cache policy carry `Cache-Control: private`, including 404, 405 and errors.
- 1xx, 204 and 304 responses no longer carry `Content-Length` (RFC 9110 §8.6; `Content-Length: 0` on 204 was a violation).
- The three new rejections under Language: mut-returning functions, zero values of identity types, and `@errors` on non-function declarations.
- Level-6 (default) `compress:` output bytes change: the lazy-match threshold went from 16 to 12. The compression ratio stays on par with zlib.

### Performance

- HTTP — measured on bench/httparena, our own harness rather than an official HttpArena result. It uses the HttpArena load generators and request files on a 64-vCPU GitHub Actions runner, with 32 server cores, and compares against Go's net/http. Sober / Go ratios:

  | Test | Sober / Go |
  |---|---|
  | baseline | 3.0× |
  | pipelined | 16× |
  | limited-conn | 7.2× |
  | json | 3.1× |
  | json-tls | 2.3× |
  | json-comp | 1.3× |
  | async | 1.9× |

  - latency-500k-8cpu holds the 500K req/s target at p99 0.28 ms, while Go falls behind the rate and its p99 grows to seconds.
  - latency-1m sustains 998K req/s at p99 0.13 ms.
  - No non-2xx responses in any test.
- Memory: server RSS, compared with a run earlier in this cycle (before the two fixes below):

  | Test | Before | After |
  |---|---|---|
  | baseline | 321 MB | 140 MB |
  | latency-10k | 254 MB | 89 MB |
  | json-comp | 432 MB | 191 MB |
  | json-tls | 637 MB | 388 MB |
  | async | 898 MB | 814 MB |

  Two changes account for most of this:
  - region pages are kept out of transparent huge pages on THP=always machines
  - a waiting task releases the regions of dead depths
- Connections: async at 32k connections runs five rounds with no errors or reconnects. 48k connections locally also run with no reconnects (previously a va_exhausted death).
- Timers: `os.Sleep` waits are kept in a per-worker clock table instead of one io_uring entry each. async moves from 1.7× to 1.9× of Go between the GHA runs before and after; locally, async uses 13–16% less CPU per request, and rps is up 17% at 16k connections.
- Compiler:
  - fixed a hole where calls through function values paid for extra zeroing of the result slot (HTTP keep-alive cycles −5–6% locally)
  - frame-slot and spill-slot coloring
  - calls that never return now end their block
  - deflate level-6 tuning (json-comp instructions −5%)
- HTTP: request headers are scanned once, there is a fast path for response headers, and Accept-Encoding is read only for compressible responses.

### Fixes

- `RegionExceeded{cause: va_exhausted}` at 48k concurrent connections (per-connection address space — see `region:` above).
- Not stopping on SIGTERM as a container's PID 1 (above).
- 204 responses carried `Content-Length: 0`.
- Five cases where `sober check` and `sober build` disagreed:
  - if branches in a `T?`-expected position
  - closures capturing a value narrowed by a nil check
  - a trailing nil in a block-bodied lambda
  - `g(x)?` on a closure value in a value position
  - mut-returning functions
- `sober check std/<pkg> --test` did not check test bodies.
- Three constant-time fixes in std/tls and std/crypto, all found by the `@secret` check:
  - the X25519 all-zero check now uses a constant-time compare
  - early exit on the long zero-padding path in the TLS record layer
  - RSA-PSS self-verification

### Distribution

- Each tag publishes a toolchain image to ghcr.io/sober-lang/sober (alpine + sober, byte-identical to the release tarball). `FROM ghcr.io/sober-lang/sober:0.6.1` works.

## v0.6.0 (2026-10-20)

The Web release: networking, an HTTP/1.1 server, TLS 1.3 and the cryptography under it are now part of std, written in Sober. The language gains closures, and the whole std API went through a naming review (breaking — see "Renamed" below). The language specification is now written down as rules (docs/spec), and the std reference is generated from the sources.

### Language

- Closures: a lambda placed in a value position — a parameter or result of a named function type, a function-typed struct field, or its option `F?` — is a closure. It captures immutable values by copy at the point of creation and may cross function boundaries as an argument, a result or a field. Capturing a mut binding or an identity type (task scopes and handles, channel ends, `net.Conn`, …) is rejected, and `return` is not allowed in its body (it can outlive the function that made it). Anonymous function-typed parameters keep the existing expansion (no change in generated code)
- Borrowed function parameters: in a named function type such as `type Stream func(emit func([]byte) error?) error?`, the anonymous function-typed parameter (`emit`) is a borrow. It can be called, passed on to another borrow position, or captured by an inlined lambda or a for body — binding it, storing it, returning it, or capturing it in a closure or a child task is rejected. A lambda in a borrow position may capture identity types such as `net.Conn`
- Function-typed values may return `error?` (`func(net.Conn) error?`), `f(x)?` works on them, and a named function can be passed where a function type is expected
- A call of a function-typed parameter can drive a for loop: `for b <- recv(k)? { … }`
- `@errors` can name a function-typed parameter (`@errors(Bad, recv, send)`): the labels of that parameter's failures are taken from the argument at each call site
- `std/internal/…` packages can only be imported from inside std
- First analyzer warnings (they do not change what is accepted): waiting inside a lease window, and nesting two windows on the same `task.Local`
- Clearer messages for three rejections that used to be reported without a position or reason (switch on a string value, comparing `T?` with a value, wrong argument count)

### Standard library

- net (new): `Listen` / `Accept` / `Dial` / `Recv` / `Send` / `Port` as for-loop generators that close on exit, and `net.Serve(l, handle, budget:, conns:, reject:)` — one task per connection, failures and deaths of a connection are absorbed, connections over the limit get the `reject:` bytes without running user code. The runtime uses io_uring per worker (multishot accept / recv into provided buffers, kernel ≥ 6.1) and falls back to epoll automatically when io_uring is not available. Output does not depend on the backend
- http (new): an HTTP/1.1 server — `http.ServeConn(c, route, maxHead:, maxBody:, compress:, work:)` with keep-alive and pipelining, chunked request bodies, 413 / 431 limits; a router as a plain table (`[]http.Route` with `Mount` / `Merge` / `Dispatch` / `Param`, static > `:param` > `*rest` regardless of order, 405 with `Allow`) and before / after middleware; response headers, `Form`, `JsonDoc`; streamed response bodies (`Response{stream: …}` with a known length); gzip responses (`compress: http.Gzip{level: …}`, `Vary`, `Accept-Encoding`). `http.ServeWith(recv, send, …)` serves over any transport (TLS uses it)
- tls (new): a TLS 1.3 server — `tls.Serve(addr, cfg, k)` hands only completed handshakes to `k`; `tls.Load` / `tls.Parse` for PEM certificates and keys, ALPN; X25519, AES-128-GCM and ChaCha20-Poly1305, RSA-PSS certificates; `tls.Recv` / `tls.Send` look like their net counterparts; errors are `tls.HandshakeFailed` / `tls.BadRecord` / `tls.Closed`. Server side only; no resumption or 0-RTT
- crypto (new): SHA-256, HMAC-SHA256, HKDF-SHA256, ChaCha20, Poly1305, ChaCha20-Poly1305, AES-128-GCM (AES-NI + PCLMULQDQ), X25519, RSA-PSS signing and verification (MULX / ADX Montgomery multiplication), PKCS#8 DER and PEM, constant-time helpers (`crypto.Equal` / `Select` / `Wipe`) and the system random source. Checked against RFC and Wycheproof vectors; a gate checks that the secret-dependent code has no secret-dependent branches
- compress/flate, compress/gzip, hash/crc32 (new): deflate levels 0–9 (zlib-compatible settings, dynamic Huffman; compression ratio on par with zlib), gzip framing, CRC-32 with a PCLMULQDQ path
- binary (new): `binary.Load64` — an 8-byte little-endian read with a single bounds check
- pool: `pool.Scratch`, a fixed-capacity workspace with generation tags, used with worker-local leases
- io: deadline expiry is now its own label `io.Expired` (previously reported as `io.Timeout`)
- os: `os.Sleep` yields the worker in task programs and returns early at the scope deadline; `os.SleepExpired` reports whether it did

### Concurrency (std/task)

- Deadlines: `task.Run(body, deadline: 500 * task.MS)` sets a relative deadline on the scope, inherited by descendants (the earlier one wins). It bounds waiting, not computing: after the deadline, I/O calls return `io.Expired` and network waits are cut
- `task.Run(body, wait: true)`: direct children that do not fit the budget wait for room instead of running inline
- Children that run inline because they did not fit the budget are now counted in the ledger; `task.Ledger()` reports failures and deaths per pool, and `task.MarkFailed(pool)` counts a failure at a boundary
- Worker-local leases: `task.NewLocal` / `task.Lease` lend a per-worker workspace inside a window. Every window sees a fresh value, so reuse is never observable; it keeps per-connection memory independent of the number of connections (gzip workspace in http)
- When a task dies, I/O waits of its descendants are cut with `io.Expired` (a scope without a deadline could previously hang forever)
- A child whose handle is discarded (`_ = task.Spawn(…)`) no longer leaves memory behind in a scope that never returns (such as `net.Serve`'s accept loop)
- Each child task has its own region slot size: 512 MiB for a child without `budget:`, the power of two at or above the declared value otherwise (the main task keeps `SOBER_REGION_MB`). A child without `budget:` that piles more than that into one region dies with `RegionExceeded{cause: slot_capacity}` — declare `budget:` for large workspaces. Running out of address space is now reported as `RegionExceeded{cause: va_exhausted}` (it was misreported as `slot_capacity`). (this is what lets `net.Serve` hold 16k concurrent connections)

### Renamed (API review — no aliases are kept)

The 0.6.0 API review renames abbreviations and provisional names to the naming rules (language.md §34). Old names are removed, not deprecated:

| Package | Old | New |
|---|---|---|
| json | `Value` variants `Num` / `Str` / `Arr` | `Number` / `String` / `Array` |
| json | `DupKey` (`InvalidJson` kind) | `DuplicateKey` |
| json | `DecString` / `DecBool` / `DecInt` / `DecFloat` | `ParseString` / `ParseBool` / `ParseInt` / `ParseFloat` |
| json | `Object` (function) / `Value` variant `Obj` | `NeedObject` / `Object` |
| builder | `PushStr` | `PushString` |
| compress/flate | `Prep` | `Prepare` |
| http | `Request.hdrs` / `Response.hdrs` (fields) | `headers` |
| http | `Response.ctype` (field) | `contentType` |
| http | `Route.h` / `Route.mw` (fields) | `handler` / `middleware` |
| os | `SleepCut` | `SleepExpired` |
| crypto | `Eq` | `Equal` |
| crypto/pem | `Decode` | `Parse` |
| hex | `Encode` / `Decode` | `Format` / `Parse` |
| strings | `FormatInt` | `convert.FormatInt` (moved to std/convert — number/string conversion lives in convert) |
| utf8 | `Valid` / `IndexInvalid` / `InvalidUtf8` (error label) | `strings.Valid` / `strings.IndexInvalid` / `strings.InvalidUtf8` (string validity lives in strings) |
| utf8 | `Parse` | removed — write `string(b)` (its implementation moved inside std) |
| std/floatfmt (package) | `floatfmt.…` | removed — use `FormatFloat` / `FormatFixed` / `ParseFloat` in `std/convert` and `Bits` / `FromBits` in `std/math` |
| std/conv (package) | `conv.…` | `std/convert` — `convert.…` |
| std/par (package) | `par.…` | `std/task` — `task.…`. Renamed inside: `Scope` (function) → `Run`, `S` (type) → `Scope`, `Task[T]` → `Handle[T]`, `Tx` / `Rx` → `Sender` / `Receiver`, `NewChan` → `NewChannel`, `TaskDied` → `ChildDied`, `Fail` → `MarkFailed`, `LeaseBlk` → `LeaseBlock` (the rest keep their names) |

Pairs that are intentionally one-sided (for example `SealTo` without `OpenTo`) are now marked on the declaration instead of being filled in.

Packages under `std/internal/…` are implementation details of std and cannot be imported from outside std (std/floatfmt, the implementation of `string(b)` and the TLS handshake state machine std/tls/hs, now std/internal/hs, moved there). std/utf8 stays as the package of validated views (`Check` / `View` / `Str` / `Bytes`).

### Other breaking changes

- Deadline expiry is `io.Expired`, no longer `io.Timeout` (match both if you handled timeouts generically)
- `sober build -o <path>` writes `<path>.tmp` and renames it into place (like `go build -o`): the output gets a new inode each time, so hard links are not kept and the previous file's owner and mode are not inherited
- A child task without `budget:` is limited to 512 MiB per region (see above)

### Documentation

- docs/spec: the language specification as rules — 13 chapters, 165 rules, each linked to accepted and rejected examples under examples/ that a gate runs (currently in Japanese)
- docs/std: a reference for every std package, generated from the doc comments in the sources; a gate checks that it matches the sources and lints the doc comments (currently in Japanese)

### Performance

- HTTP: on the bench/httparena harness (the HttpArena load generators and request files, both servers on 32 vCPUs on GitHub Actions, compared with Go's net/http), Sober is ahead or level on every test we run — baseline 2.8×, pipelined 15×, limited-conn 7.3×, json-comp 1.3×, json-tls 1.6×, async 1.6×; 8gbit level at the rate cap with 2.6× less CPU; latency-1m holds 998K of the 1M req/s target at p99 0.16 ms (Go falls behind the rate and its p99 grows to seconds). This is our own harness, not an official HttpArena result
- Cryptography: an RSA-2048 PSS signature takes 12 M instructions (from 222 M in the first version), on par with Go's crypto/rsa; AES-128-GCM runs at about 2.6 instructions per byte in the record layer; X25519 is 7× faster than the first version
- Compiler, measured on the benchmark suite (2026-10-19 official run, see the README charts): memory — revcomp RSS 48.6 → 24.4 MB (now below Rust) and knucleotide 75.6 → 52.7 MB (within 2 MB of Rust); speed — word-sized reads and copies, more partial inlining, and lighter region handling around functions that never return. Against Rust, 7 of the 9 sequential benchmarks are at or below 1.03×, nbody is 1.17× and revcomp 1.48× (its ratio moves a lot with the measurement window); the Web-style benchmarks jsonapi / routing / logagg are at 1.22× / 1.13× / 1.16×
- Self-build: more of the per-function work runs in the parallel lowering stage, and the loader's per-file checks run in parallel

### Fixes

- Fixed a memory leak where the result of an inlined call (a function with a mut or function-typed parameter) inside a loop was built in an outer region and accumulated on every iteration; two related leaks of the same kind were found and fixed by an exhaustive check
- Fixed a miscompilation where region enter was removed for a function whose region depth is computed from its caller's depth
- Fixed the record of a channel created inside a loop being placed in the per-iteration region and overwritten
- Fixed several cases where `sober check` and `sober build` disagreed (one accepted a program the other rejected)

## v0.5.4 (2026-10-14)

### Language

- Fallible for: a generator call that can fail may drive a for loop (`for chunk <- io.Chunks(f)? { … }`); the failure is returned by the for itself
- Scope errors: inside a par scope's body, `?` records the failure as the scope's failure; at the exit, an unclaimed child error takes precedence
- Partial literals: `T{a: 1}` writes some fields by name and fills the rest with zero values. Fields of sealed types (and identity types, transitively) are excluded so witnesses cannot be forged; `panic` labels follow the same rule
- Zero values of identity types are rejected (including transitively through fields)
- Breaking: `ReadFd` / `SetFd` are gone — the standard streams are the values `io.Stdin` / `io.Stdout` / `io.Stderr` (`io.SetFile` for redirection); `EntryKind` `File` is renamed `Regular`
- Implicit freeze now also covers for-loop generators

### Standard library

- io: open files (`Open` / `Close` / `ReadAll`) and zero-copy streaming reads — `for c <- io.Chunks(f)? { … }` lends a view per iteration (`Lines` / `Bytes` / `Raw`; `ChunksAt` reads from an offset). A 400 MB file scans in 420 KB of RSS. The runtime now submits file reads and writes through io_uring (one ring per worker; idle workers sleep on the ring)
- sort (new): `sort.Order(n, less)` returns indices in stable order; `sort.OrderUnstable` is the deterministic unstable variant (pdqsort-class, no randomness — same input, same order, checked by a gate)
- json: decode and encode sped up (below)

### Performance

Relative to v0.5.3, jsonapi cycles versus Rust improved by −15%, and memory is the headline: routing RSS 110.9 → 16.2 MB and jsonapi 33.7 → 26.2 MB (both below the Rust twins), knucleotide 88.5 → 75.6 MB, 1brc 134 → 0.6 MB (that benchmark now uses the plain `io.Chunks` loop; its cycles +5% is the honest price of the rewrite). The benchmark code is otherwise unchanged:

- Fixed a loop-body range bug in region lightening: an inner loop stopped the scan, so the outer loop's per-iteration region enter was wrongly elided and per-iteration values leaked into the function region. Restoring the promise ("a loop body is a scope") is what recovers the routing / jsonapi RSS; logagg pays +0.4% instructions for it
- Bulk-copy recognition: element-appending loops, ranged copies, ranged writes into `io.Writer`, and constant-fill loops lower to a single grow + copy / fill
- map growth rewinds the allocation point when its index is at the region tip instead of stacking dead index generations (knucleotide RSS −11 MB, logagg cycles −8%)
- json: duplicate-key check and field lookup compare bytes directly, ints format straight into the output, and Encode is specialized per type with pre-escaped constant key fragments
- New benchmark: external sort (bench/extsort) — wall 2.33× → 1.7× of Rust across the release, RSS flat at 177 MB from 256 MiB to 4 GiB inputs (Rust 180 MB, Go 500 MB)
- Benchmark numbers in the READMEs are now generated from `bench/data/official.tsv` and checked by a gate (no more drift between runs and prose)

## v0.5.3 (2026-10-12)

### Performance

Relative to v0.5.2, cycles versus Rust improved by routing −23%, knucleotide −18%, logagg −13%, jsonapi −10%, nbody −7%, 1brc −6%. The benchmark code is unchanged (all compiler improvements). Against Rust, the 9 sequential benchmarks now stand at 5 wins, 2 ties, 2 losses:

- Packed f64 and SLP vectorization: same-shaped floating-point operations on two adjacent words are combined into a single SSE2 packed instruction (the expression tree is copied as is, so the association order of the operations does not change). Together with the bounds-check work below: nbody instructions −33%, cycles −7%
- Broader bounds-check elimination: once a check for a large constant index has passed, checks for smaller constant indices are dropped. Functions with many constant-index checks are versioned by a single test at entry into a check-free copy and the original (when out of range, the original runs unchanged, so the panic site and output are the same)
- Fixed the region summary for loops: calls inside a loop were miscounted, so region enter/exit could not be elided (routing cycles −16%)
- The header (pointer and length) of a mut slice parameter is hoisted out of loops, and so is the computation of the region allocation limit (a few instructions fewer per append inside a loop)
- Copy forwarding: reads right after a copy now read from the source, and copies that become unused are removed
- Folding of constant branches after inlining
- Register allocation: live ranges of values carried around loops are split more finely, and the choice of what to evict on overflow was revised (fewer round-trip copies)
- Small instruction-selection improvements (three-operand imul for constant multiplies, operand swapping for commutative operations, eliminating reloads right after a write). The result slot of a struct-returning call is no longer shared with other calls (sharing kept it from being promoted to registers after inlining)
- Regression: mandelbrot cycles +3.6% (instructions −8%). Removing the copies on the loop back edge happens to run slower on this benchmark

## v0.5.2 (2026-10-11)

### Language

- Added builtin clone(x): returns a shallow mut copy of a slice / map (the dual of freeze — the fix for "I passed it read-only and it froze"). Ships with Lean typing rules and a soundness proof
- Field privacy (soundness fix, breaking change): fields of a struct declared in another package can no longer be written from outside (assignment, index/map stores, delete, mut passing), and fields holding mutable contents can no longer be read from outside. This closes holes where a type's invariants (the utf8.View seal, std/table internals, …) could be broken externally
- Fixed gaps in the freeze-uniqueness rules: writes after `freeze(if …)` / `freeze(append(…))`, and par children capturing a mut container through an immutable binding, are now rejected

### Performance

Relative to v0.5.1, cycles versus Rust improved by routing −48%, jsonapi −31%, knucleotide −17%, logagg −14%. The benchmark code is unchanged (all compiler improvements):

- Function-entry slot zeroing is now skipped for words that are always written before being read; small remainders become store sequences and are sunk past early-return paths (the rep stosq microcode startup disappears)
- Fixed two pass-ordering holes in the post-inline optimization pipeline (unpruned φ cycles; region elision not re-applied)
- Fixed a bug in the region-lightening analysis (misread depth operand of relocate — per-iteration region enter/exit greatly reduced)
- SROA now sees through constant geps, eliminating whole-struct copies of by-value parameters
- Spill-slot coalescing and elimination of reloads right after definition (fewer register-allocation copies)
- Self-build: ~3% faster (shared typing tables and more), compiler binary −7%

## v0.5.1 (2026-10-11)

### Language

- Implicit freeze: placing a mut container where an immutable one is expected (call arguments, return values, field assignment, composite fields, literal elements, append elements, index/map stores, assignment to an immutable location, channel sends) now freezes it implicitly. Bindings `x := m` do not freeze (they remain aliases, as before). Explicit freeze still works. See docs/language.md §17
- Freeze uniqueness is now enforced statically (soundness fix): closed a hole where a stale mut alias could write to frozen contents after a freeze. A freeze that cannot be proven unique is rejected by the checker (rules U1–U3, cross-checked against the Lean predicate uniqFreeze). The same rules apply to implicit freezes
- The contents of a mut parameter do not escape the callee (U3) — now a language promise

### Standard library

- std/strings: added Cut / CutLast / TrimPrefix. The resulting substrings are returned as string without re-validating UTF-8

### Performance

- UTF-8 boundary-check elision: boundary checks provable as ASCII are removed from the machine code (1brc instructions −3.5%)
- Calling-convention improvements (fewer spills across cold calls) and rebalanced inlining budgets (routing cycles −9%)
- Self-build: eliminated a duplicated typing pass (build ~3.6% faster, checker RSS −41 MB)

### Fixes

- Closed a hole where `sober run` / `sober test` skipped the freeze-uniqueness rules
- Closed a hole where a par child could capture a mut container through an immutable binding (freeze before Spawn)

## v0.5.0 (2026-10-10)

First public release.

- Language, compiler, standard library, benchmarks and documentation
- Bootstraps from source: Zig 0.15.2 builds stage1 (the frozen compiler), then the bootstrap/ chain builds the current compiler
- Produces static x86-64 Linux binaries (no libc dependency)
