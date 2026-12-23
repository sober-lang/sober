#!/usr/bin/env bash
# reqinstmut: 要求あたりの命令数の線（scripts/reqinst.sh）が、変異で鳴ること。変異は std の決まった行へ当てるので、std の形が変わって当たらなくなった時も
# FAIL になる（枝のゲートでは回らないので、レベル3〔@place nightly〕で見る）。中身 = scripts/reqinst.sh --mut
#   scripts/reqinstmut.sh
cd "$(dirname "$0")/.."
exec scripts/reqinst.sh --mut
