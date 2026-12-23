# std/crypto/chacha20poly1305

日本語

`import "std/crypto/chacha20poly1305"`

AEAD\_CHACHA20\_POLY1305（RFC 8439 2.8 — 鍵 32 バイト・nonce 12 バイト・tag 16 バイト）。Open は tag を crypto.Equal（定数時間）で照合し、食い違えば平文を返さない。同じ鍵で nonce を 2 回使ってはならない（2 つの暗号文の xor から平文の xor が漏れ、Poly1305 の鍵も同じになって tag を偽造できる）

```sober
ct := crypto.chacha20poly1305.Seal(key, nonce, ad, pt)?       // 暗号文 ‖ tag
pt := crypto.chacha20poly1305.Open(key, nonce, ad, ct)?       // 改竄なら crypto.chacha20poly1305.TagMismatch
```

record 層向けの API（aesgcm と同じ形）: Prepare（鍵の長さを見る）・SealTo（head ‖ 暗号文 ‖ tag）・OpenAt（b[off, off + n) をコピーせずに検証してから復号）・OpenAtInto（平文を呼び手の列 dst[at:] へ）。MACは入力を繋がずにcrypto.poly1305.SumAeadで

## KeySize

```sober
const KeySize = 32
```

長さの定数（バイト）

鍵の長さ

## NonceSize

```sober
const NonceSize = 12
```

長さの定数（バイト）

nonce の長さ

## Overhead

```sober
const Overhead = 16
```

長さの定数（バイト）

Seal の暗号文が平文より長くなる分（tag）

## WrongKeyLength

```sober
type WrongKeyLength error
```

鍵の長さが KeySize（32 バイト） でない

## WrongNonceLength

```sober
type WrongNonceLength error
```

nonce の長さが NonceSize でない

## Truncated

```sober
type Truncated error
```

暗号文が tag（Overhead）より短い

## SliceOutOfRange

```sober
type SliceOutOfRange error
```

[off, off + n) か宛先の [at, at + n) が切片の外

## TagMismatch

```sober
type TagMismatch error
```

tag が合わない（暗号文・ad・nonce・鍵のどれかが違う）

## Key

```sober
type Key struct {
    key []byte @secret
    seal keySeal
}
```

鍵（Prepare の結果 — ChaCha20 は鍵の展開を持たないので鍵そのもの）

## Prepare

```sober
@errors(WrongKeyLength)
@secret(key)
@effects(!io, !block, !nondet)
func Prepare(key []byte) (Key, error?)
```

key の Key（鍵の長さはここで見る）

失敗のラベル: [`WrongKeyLength`](#wrongkeylength)

## Seal

```sober
@errors(WrongKeyLength, WrongNonceLength)
@secret(key)
@bless
@effects(!io, !block, !nondet)
func Seal(key []byte, nonce []byte, ad []byte, pt []byte) ([]byte, error?)
```

pt を暗号化して tag を付けたもの（暗号文 ‖ tag）。nonce は同じ鍵で 1 回だけ使う

失敗のラベル: [`WrongKeyLength`](#wrongkeylength)・[`WrongNonceLength`](#wrongnoncelength)

## Open

```sober
@errors(WrongKeyLength, WrongNonceLength, Truncated, SliceOutOfRange, TagMismatch)
@secret(key)
@effects(!io, !block, !nondet)
func Open(key []byte, nonce []byte, ad []byte, sealed []byte) ([]byte, error?)
```

Seal の逆（tag を照合してから復号する）

失敗のラベル: [`WrongKeyLength`](#wrongkeylength)・[`WrongNonceLength`](#wrongnoncelength)・[`Truncated`](#truncated)・[`SliceOutOfRange`](#sliceoutofrange)・[`TagMismatch`](#tagmismatch)

## SealInto

```sober
@bless
@effects(!io, !block, !nondet)
func SealInto(k Key, nonce []byte, ad []byte, pt []byte, head []byte, tail []byte, dst mut []byte, at int) int
```

SealToの宛先を呼び手の列dst[at:] にした形（aesgcm.SealIntoと同じAPI — 書いたバイト数・入らなければ / nonceの長さが違えば −1）。SealToの結果をコピーする（ChaChaは鍵ストリームの列を作るので直書きの得が無い — 作業の列は呼び手のregionに積もる）

## SealTo

```sober
@errors(WrongNonceLength)
@bless
@effects(!io, !block, !nondet)
func SealTo(k Key, nonce []byte, ad []byte, pt []byte, head []byte, tail []byte) ([]byte, error?)
```

head ‖ 暗号文 ‖ tag（平文 = pt ‖ tail — tailは呼び手がptに繋いでコピーせずに渡す後ろの数バイト。無ければ []byte{}・aesgcm.SealToと同じAPI）。nonce は同じ鍵で 1 回だけ使う（Seal と同じ）・nonce の長さが違えば WrongNonceLength

失敗のラベル: [`WrongNonceLength`](#wrongnoncelength)

対の `OpenTo` は実需まで足さない（[language.md 34 節](../language.md) の規則 2）。

## OpenAt

```sober
@errors(WrongNonceLength, Truncated, SliceOutOfRange, TagMismatch)
@effects(!io, !block, !nondet)
func OpenAt(k Key, nonce []byte, ad []byte, b []byte, off int, n int) ([]byte, error?)
```

b[off, off + n)（暗号文 ‖ tag）をコピーせずにtagを照合してから復号した平文。nonceの長さが違う・nがtagより短い・[off, off + n) がbの外ならそれぞれ WrongNonceLength・Truncated・SliceOutOfRange

失敗のラベル: [`WrongNonceLength`](#wrongnoncelength)・[`Truncated`](#truncated)・[`SliceOutOfRange`](#sliceoutofrange)・[`TagMismatch`](#tagmismatch)

対の `SealAt` は実需まで足さない（[language.md 34 節](../language.md) の規則 2）。

## OpenAtInto

```sober
@errors(WrongNonceLength, Truncated, SliceOutOfRange, TagMismatch)
@effects(!io, !block, !nondet)
func OpenAtInto(k Key, nonce []byte, ad []byte, b []byte, off int, n int, dst mut []byte, at int) (int, error?)
```

b[off, off + n)（暗号文 ‖ tag）を呼び手の列 dst[at:] へ開いて、平文の長さ m = n − Overhead を返す（aesgcm.OpenAtIntoと同じAPI — 平文 = dst[at, at + m)・dst[at, at + n) が dst の外なら SliceOutOfRange）。tag を照合してから復号した結果をコピーする（tag が合わなければ dst に書かない）

失敗のラベル: [`WrongNonceLength`](#wrongnoncelength)・[`Truncated`](#truncated)・[`SliceOutOfRange`](#sliceoutofrange)・[`TagMismatch`](#tagmismatch)
