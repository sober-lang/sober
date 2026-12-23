#!/usr/bin/env bash
# unittest_mut（gates）: scripts/unittest.sh のミュータントと別の構成の実行の前半（--part mut1・後半は unittest_mut2）。素のテストはゲート unittest
exec "$(dirname "$0")/unittest.sh" --part mut1
