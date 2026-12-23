# std/hex

日本語

`import "std/hex"`

バイト列の小文字の 16 進表記（Format）と、その逆向きの読み（Parse）

## Format

```sober
@effects()
func Format(b []byte) string
```

b の小文字の 16 進表記（1 バイト 2 桁 — Go の hex.EncodeToString・sha256sum の出力と同じ綴り）。逆向きはParse（[language.md 34 節](../language.md)のFormat ⇄ Parseの系統）。表引きなので秘密の値（鍵）には使わない（定数時間でない — std/cryptoの規律の外）

```sober
hex.Format(hash.Sha256(bytes("abc")))   // "ba7816bf…"
```

## Malformed

```sober
type Malformed error {
    pos int
}
```

Parse の入力が 16 進の綴りでない（奇数の長さ・0-9 a-f A-F 以外の文字）。pos = 16 進でない最初の文字の位置（奇数の長さは入力の長さ）

## Parse

```sober
@errors(Malformed)
@effects()
func Parse(s string) ([]byte, error?)
```

16 進の綴り s のバイト列（大文字・小文字とも受ける — 暗号のテストベクタの読み）

失敗のラベル: [`Malformed`](#malformed)
