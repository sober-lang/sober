#!/usr/bin/env bash
# unittest_mut2（gates）: scripts/unittest.sh のミュータントと別の構成の実行の後半（--part mut2・前半は unittest_mut）
exec "$(dirname "$0")/unittest.sh" --part mut2
