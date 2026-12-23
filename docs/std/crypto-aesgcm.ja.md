# std/crypto/aesgcm

日本語

`import "std/crypto/aesgcm"`

AES-128-GCM（NIST SP 800-38D — 鍵 16 バイト・nonce 12 バイト・tag 16 バイト）。本体は x86 の AES-NI + PCLMULQDQ + SSSE3 の専用命令の実装で、ソフトの AES は書かない（表引きは定数時間にならない）: 専用命令の無い機械・x86 の最適化のバックエンド以外の出力では Available() = false で、Seal / Open は NoHardware を返す（TLS は suite の選択で ChaCha20-Poly1305 に倒れる）。SOBER\_NOAES=1 で専用命令の無い機械を装える。同じ鍵で nonce を 2 回使ってはならない（CTR の鍵ストリームが重なって平文の xor が漏れ、GHASH の鍵 H も解けて tag を偽造できる）

```sober
if crypto.aesgcm.Available() { ct := crypto.aesgcm.Seal(key, nonce, ad, pt)? }
```

record層向けのAPI: 鍵の展開はPrepareで1回（接続ごと方向ごと — 鍵の表は以後読むだけ）・recordごとは小さい状態の列（計数器・GHASHのバッファ・端のブロック）を1本だけ作る。SealTo は head ‖ 暗号文 ‖ tag を 1 回の確保に直に書き、OpenAt は b[off, off + n) を平文の列へ復号しながら検証する（tag が合わなければ平文を 0 で消して TagMismatch — 平文は外へ出ない）

```sober
k := crypto.aesgcm.Prepare(key)?
rec := crypto.aesgcm.SealTo(k, nonce, ad, pt, hdr, tail)?     // hdr ‖ 暗号文（pt ‖ tail）‖ tag
pt := crypto.aesgcm.OpenAt(k, nonce, ad, buf, off, n)?        // buf[off, off + n) = 暗号文 ‖ tag
m := crypto.aesgcm.OpenAtInto(k, nonce, ad, buf, off, n, mut dst, at)?  // 平文 = dst[at, at + m)（dst[at, at + n) を使う）
```

## KeySize

```sober
const KeySize = 16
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

## NoHardware

```sober
type NoHardware error
```

この機械で AES-GCM の専用命令の実装を使えない（AES-NI / PCLMULQDQ / SSSE3 が無い・SOBER\_NOAES=1・x86 の最適化のバックエンド以外の出力）

## WrongKeyLength

```sober
type WrongKeyLength error
```

鍵の長さが KeySize（16 バイト — AES-128 だけを受ける） でない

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

tag が合わない

## Available

```sober
@effects(!io, !block, !nondet)
func Available() bool
```

この機械で Seal / Open が使えるか

## Key

```sober
type Key struct {
    ctx []byte @secret
    seal keySeal
}
```

展開した鍵（Prepare の結果 — 鍵の展開 11 段・GHASH の H^1〜H^8 と定数を持つ表。Prepare の後は Sober からも専用命令の実装からも書かない — record の状態が番地で指す）

## Prepare

```sober
@errors(NoHardware, WrongKeyLength)
@secret(key)
@effects(!io, !block, !nondet)
func Prepare(key []byte) (Key, error?)
```

key を展開した Key（専用命令の有無と鍵の長さはここで見る）

失敗のラベル: [`NoHardware`](#nohardware)・[`WrongKeyLength`](#wrongkeylength)

## Seal

```sober
@errors(NoHardware, WrongKeyLength, WrongNonceLength)
@secret(key)
@bless
@effects(!io, !block, !nondet)
func Seal(key []byte, nonce []byte, ad []byte, pt []byte) ([]byte, error?)
```

pt を暗号化して tag を付けたもの（暗号文 ‖ tag）。nonce は同じ鍵で 1 回だけ使う

失敗のラベル: [`NoHardware`](#nohardware)・[`WrongKeyLength`](#wrongkeylength)・[`WrongNonceLength`](#wrongnoncelength)

## Open

```sober
@errors(NoHardware, WrongKeyLength, WrongNonceLength, Truncated, SliceOutOfRange, TagMismatch)
@secret(key)
@effects(!io, !block, !nondet)
func Open(key []byte, nonce []byte, ad []byte, sealed []byte) ([]byte, error?)
```

Seal の逆（復号しながら GHASH を畳み、tag を crypto.Equal で照合する — 合わなければ平文を消して TagMismatch）

失敗のラベル: [`NoHardware`](#nohardware)・[`WrongKeyLength`](#wrongkeylength)・[`WrongNonceLength`](#wrongnoncelength)・[`Truncated`](#truncated)・[`SliceOutOfRange`](#sliceoutofrange)・[`TagMismatch`](#tagmismatch)

## SealTo

```sober
@errors(WrongNonceLength)
@bless
@effects(!io, !block, !nondet)
func SealTo(k Key, nonce []byte, ad []byte, pt []byte, head []byte, tail []byte) ([]byte, error?)
```

head ‖ 暗号文 ‖ tag（平文 = pt ‖ tail — tailはTLS 1.3の内側の型と詰め物のような後ろの数バイトを、呼び手がptに繋いでコピーせずに渡すAPI。無ければ []byte{}）。nonceは同じ鍵で1回だけ使う（Sealと同じ）・nonceの長さが違えばWrongNonceLength（1回の確保 — 宛先のその場で暗号化してGHASHを畳む。作業域はrecord 1つに1本）

失敗のラベル: [`WrongNonceLength`](#wrongnoncelength)

対の `OpenTo` は実需まで足さない（[language.md 34 節](../language.md) の規則 2）。

## SealInto

```sober
@bless
@effects(!io, !block, !nondet)
func SealInto(k Key, nonce []byte, ad []byte, pt []byte, head []byte, tail []byte, dst mut []byte, at int) int
```

SealTo の宛先を呼び手の列 dst[at:] にした形（head ‖ 暗号文 ‖ tag を dst へ書いて、書いたバイト数を返す — 入らなければ −1・nonce の長さが違えば −1）。ptの16の倍数の部分はCTRがptからdstへ直に書く（Soberのコピーなし）。作業の列（recordの状態 — 計数器・GHASHのバッファ・端）は呼び手のregionに積もるので、送りのparkの深度を空けたい呼び手は式ブロックで包む

## OpenAt

```sober
@errors(WrongNonceLength, Truncated, SliceOutOfRange, TagMismatch)
@effects(!io, !block, !nondet)
func OpenAt(k Key, nonce []byte, ad []byte, b []byte, off int, n int) ([]byte, error?)
```

b[off, off + n)（暗号文 ‖ tag）を復号した平文（OpenAtIntoの宛先を新しい列にした形）。nonce の長さが違う・n が tag より短い・[off, off + n) が b の外ならそれぞれ WrongNonceLength・Truncated・SliceOutOfRange・tag が合わなければ TagMismatch

失敗のラベル: [`WrongNonceLength`](#wrongnoncelength)・[`Truncated`](#truncated)・[`SliceOutOfRange`](#sliceoutofrange)・[`TagMismatch`](#tagmismatch)

対の `SealAt` は実需まで足さない（[language.md 34 節](../language.md) の規則 2）。

## OpenAtInto

```sober
@errors(WrongNonceLength, Truncated, SliceOutOfRange, TagMismatch)
@effects(!io, !block, !nondet)
func OpenAtInto(k Key, nonce []byte, ad []byte, b []byte, off int, n int, dst mut []byte, at int) (int, error?)
```

b[off, off + n)（暗号文 ‖ tag）を呼び手の列 dst[at:] へ復号して、平文の長さ m = n − Overhead を返す（平文 = dst[at, at + m)）。dst[at, at + n) を使う（平文の後ろの Overhead バイトまでは、半端のブロックの CTR が書く作業の席 — 中身は決めない）。tag が合わなければ dst[at, at + n) を 0 で消して TagMismatch（平文は外へ出ない）。nonce の長さが違えば WrongNonceLength・n が tag より短ければ Truncated・[off, off + n) が b の外か dst[at, at + n) が dst の外なら SliceOutOfRange（この3つでは dst に書かない）

失敗のラベル: [`WrongNonceLength`](#wrongnoncelength)・[`Truncated`](#truncated)・[`SliceOutOfRange`](#sliceoutofrange)・[`TagMismatch`](#tagmismatch)
