# std/compress/zlib

日本語

`import "std/compress/zlib"`

zlib（RFC 1950）の符号化と復号（中身は std/compress/flate）。HTTP の Content-Encoding: deflate の本文はこの形（RFC 9110 8.4.1.2）

## Encode

```sober
@effects(!io, !block, !nondet)
func Encode(data []byte, level int) []byte
```

data を zlib（RFC 1950）に符号化する: 2 バイトのヘッダ（CMF 78: deflate・ウィンドウ 32 KiB・FLG = FLEVEL と FCHECK・辞書なし）+ compress.flate.Encode(data, level) + Adler-32（big endian）。level は flate と同じ 0〜9（範囲外は panic(arg.OutOfRange)）:

```sober
z := compress.zlib.Encode(bytes(body), 6)   // HTTP の Content-Encoding: deflate の本文
```

FLEVEL は level 0・1 で 0（最速）・2〜5 で 1・6 で 2（既定）・7〜9 で 3（最大圧縮）。Go の compress/zlib と同じヘッダ（対は Decode）

## EncodeWith

```sober
@effects(!io, !block, !nondet)
func EncodeWith(w mut compress.flate.Work, data []byte, level int) []byte
```

Encode と同じ符号化を flate の作業域 w で行う（compress.flate.EncodeWith と同じ API。結果は Encode と同じバイト列）

## MalformedHeader

```sober
type MalformedHeader error
```

Decode の入力の zlib のヘッダの形が違う（2 バイトに足りない・CM が 8 でない・ウィンドウが 32 KiB を越える・FCHECK が合わない・辞書つき〔FDICT。辞書を渡す口は無い〕・末尾の後に余りのバイト）。中身の DEFLATE の誤りは compress.flate のラベル

## Truncated

```sober
type Truncated error
```

末尾の 4 バイト（Adler-32）が足りない（切り詰め）

## ChecksumMismatch

```sober
type ChecksumMismatch error
```

末尾の Adler-32 が、復号した中身と合わない（転送や保存の途中で壊れた）

## Decode

```sober
@errors(MalformedHeader, Truncated, ChecksumMismatch, compress.flate.Malformed, compress.flate.Truncated, compress.flate.TooLarge)
@effects(!io, !block, !nondet)
func Decode(data []byte, maxSize int?) ([]byte, error?)
```

zlib（RFC 1950）の data を復号したバイト列（Encode の対）。ヘッダを確かめ、末尾の Adler-32 を照合する。maxSize は出力の上限（compress.flate.Decode と同じ。越えたら compress.flate.TooLarge・省略 = 上限なし。信頼できない入力には必ず渡す）:

```sober
body := compress.zlib.Decode(r.body, maxSize: 1 << 20)?   // Content-Encoding: deflate のリクエストの本文
```

失敗のラベル: [`MalformedHeader`](#malformedheader)・[`Truncated`](#truncated)・[`ChecksumMismatch`](#checksummismatch)・`compress.flate.Malformed`・`compress.flate.Truncated`・`compress.flate.TooLarge`
