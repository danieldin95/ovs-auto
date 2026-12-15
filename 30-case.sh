#!/usr/bin/env bash
# 阶段：case（退出码 = 业务结果；非 0 只标记用例失败，环境保持 ready）
# 运行 OVS 主测试套件与全量 DPDK Autotest 套件。
set -euo pipefail

die() { printf 'ovs case: %s\n' "$*" >&2; exit 1; }

if [[ ! -f config.h ]] || ! grep -q '^#define DPDK_NETDEV 1' config.h; then
    die 'current build is not configured with --with-dpdk; run 20-build.sh first.'
fi

echo '==> make check'
make check

echo '==> make check-dpdk'
if (( EUID == 0 )); then
    make check-dpdk
else
    sudo -n -E make check-dpdk
fi
