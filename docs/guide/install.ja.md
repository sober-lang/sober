# インストール

[English](install.md) | 日本語

Soberのコンパイラは、凍結したZig製の最初の版（stage1）から、`bootstrap/` にあるソースのスナップショットを順にビルドして作ります。Zigとソースだけで全部をビルドできます。各[リリース](https://github.com/sober-lang/sober/releases)にはx86-64 Linux用のビルド済みの静的バイナリ（`sober-v<版>-x86_64-linux.tar.gz`）も付いています — CIが同じブートストラップでビルドしたもので、展開すれば `sober` をそのまま使えます（ビルドする手順は要りません）。

## 必要なもの

- x86-64のLinux（今はこれだけ — macOS・Windows・他のCPUは今後）
- [Zig 0.15.2](https://ziglang.org/download/)（stage1をビルドするのと、ブートストラップチェーンの前半のステージの `.ll` を機械語にするのに使う）
- git

## ビルドする

```sh
git clone <this repository> sober
cd sober
(cd src/stage1 && zig build)   # stage1 — src/stage1/zig-out/bin/sober
scripts/stage2.sh              # bootstrap/ のステージを順にビルドし、最後のステージが今のコンパイラ（stage2）をビルドする
```

`scripts/stage2.sh` の初回は数分かかります（ステージごとの結果は `out/stage2/` にキャッシュされ、2回目以降はソースが変わったときだけ作り直します）。

## 使う

`bin/sober` が入口です（stage2が古ければ自動でビルドし直します）。PATHに入れておくと便利です。

```sh
export PATH="$PWD/bin:$PATH"
sober build examples/hello.sober -o hello
./hello
```

```
Hello, Sober!
```

主なコマンド:

| コマンド | すること |
|---|---|
| `sober build <file.sober> -o <out>` | 実行ファイル（静的なELF）を作る |
| `sober check <file.sober>` | 型検査と解析器だけを掛ける（実行ファイルを作らない） |
| `sober test <package>` | packageの `*_test.sober` のテストを走らせる |

コマンドとフラグの一覧は `sober --help`、コマンドごとのフラグは `sober <command> --help` で出ます。使い方の誤り（知らないフラグ・値の誤り）の終了コードは2です。

`sober build` は中間生成物を `~/.cache/sober`（`SOBER_CACHE` か `XDG_CACHE_HOME` があればそちら）にキャッシュし、2回目以降は変わった所だけを作り直します。出力の実行ファイルはキャッシュの有無で変わりません。切るには `SOBER_BUILD_CACHE=0`、格納場所の一覧と掃除は `sober cache info` / `sober cache gc` です。

## サーバを走らせる

std/net（したがってstd/http/serverとstd/tls）を使うプログラムは、環境に3つのことを求めます:

- io_uring: Dockerの既定のseccompのプロファイル（とgVisor）はio_uringを塞ぎます。そのときSoberは自動でepollにフォールバックします — 動きますが遅くなります。本来の速さには `io_uring_setup` / `io_uring_enter` / `io_uring_register` を許すプロファイルで走らせてください（例: `docker run --security-opt seccomp=unconfined …`）。io_uringのネットワークのパスはLinux 6.1以降が要ります
- memlock: ワーカーごとにio_uringのringを1本持ち、古いカーネルはringのメモリをユーザー全体の `RLIMIT_MEMLOCK` で数えます。ringの作成がENOMEMで失敗すると上と同じくフォールバックして遅くなるので、上限を上げてください（`ulimit -l unlimited`・systemdなら `LimitMEMLOCK=infinity`・Dockerなら `--ulimit memlock=-1`）。Linux 5.12以降はcgroupで数えるので、ほぼ問題になりません
- nofile: 接続1本がファイル記述子1つです。systemdや多くのシェルのsoftの上限は既定で1024 — 見込む接続の数以上に上げてください（`ulimit -n`・`LimitNOFILE=`・`--ulimit nofile=…`）

コンテナのinit（PID 1）として走らせてもSIGTERM / SIGINTで止まります（終了コード143 / 130）。tiniや `--init` は要りません。`net.Serve` か `tls.Serve` が走っていれば、新しい接続を断り、処理中の要求に答え終えてから終わります。待つのは既定で8秒までで、`docker stop` の猶予（10秒）に収まります。長くするなら `drain:` を書き、猶予もそれより長くしてください（[webサーバーのガイド12節](web-server.ja.md#12-交代の境界--バイナリを入れ替える)）。

## 開発者向け: 検査一式を回す

コンパイラ自身に手を入れるときは、`scripts/gates.sh --level 1` が、変更ごとの検査を回します。時間の掛かる検査と、ほかの変更と合わせた後の検査は、変更を取り込むときに `--level 2` が回します。手元で両方をまとめて回すには `--level 3` を使います（リリースの前だけに回す検査は `--level 4`）。入力が前回PASSしたときと同じ検査は、その記録を再利用します（`--no-cache` を付けると、記録を使わずに走らせます。`--level 3` はいつも記録を使いません）。検査一式には追加で次が要ります:
[Lean 4](https://lean-lang.org/)（`lean/lean-toolchain` の版。`cd lean && lake build` でビルドする）、Go（独立のオラクルとbenchの比較用の実装）、Rust（benchの比較用の実装）、Node.js（一部の道具）、`perf`（命令数の上限値とbench）、valgrind（リクエスト1件の命令数）、python3、clangかzig（.llの検査）、GNU as（命令のエンコーダの照合）。

道具・権限・CPUの機能・CPUの数が足りずに照合できない検査は、FAILになります。黙ってSKIPにはしません。
その照合を外すときは、`SOBER_GATES_ALLOW_SKIP` に条件の名前を空白区切りで書きます（例: `SOBER_GATES_ALLOW_SKIP="perf cpus" scripts/gates.sh --level 1`）。
FAILの行に、外すときの条件の名前が出ます。外した回の結果は `ALL PASS` ではなく `PASS with N skipped` になり、外した検査と条件の名前が出ます。

次へ: [最初のプログラム](first-program.ja.md)
