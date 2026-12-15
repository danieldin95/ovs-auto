#!/usr/bin/env bash
# 阶段：prepare（失败 = 环境 failed）
# 普通项目脚本：平台只负责 cwd、超时和输出收集，不注入平台变量、不要求平台文件。
# OVS 3.4.2 / DPDK 23.11 环境门禁；只检查，不安装依赖、不修改共享机配置。
set -euo pipefail

die() { printf 'ovs prepare: %s\n' "$*" >&2; exit 1; }

[[ $(uname -s) == Linux ]] || die 'OVS automation requires Linux.'
[[ $(uname -m) == x86_64 ]] || die 'OVS automation requires x86_64.'

# 2.16.2 禁止在本环境构建/测试；在构建前先检查源码版本。
ovs_ver=$(sed -n 's/^m4_define(\[ver\], \[\([^]]*\)\]).*/\1/p' configure.ac | head -n 1)
[[ $ovs_ver == 3.4.2 ]] || die "OVS version must be 3.4.2, got '${ovs_ver:-unknown}' (OVS 2.16.2 is forbidden here)."

for tool in make cc pkg-config python3 nproc; do
    command -v "$tool" >/dev/null || die "Missing prerequisite: $tool"
done

dpdk_ver=$(pkg-config --modversion libdpdk 2>/dev/null || true)
[[ $dpdk_ver == 23.11* ]] || die "DPDK 23.11 is required (pkg-config libdpdk=${dpdk_ver:-not found})."

# make check-dpdk 的前置条件（见 OVS 仓库 AGENTS.md）。
huge_free=$(awk '/^HugePages_Free:/ {print $2}' /proc/meminfo 2>/dev/null || true)
[[ ${huge_free:-0} -gt 0 ]] || die 'No free hugepages; DPDK AT requires hugepages to be configured.'
command -v dpdk-testpmd >/dev/null || die 'dpdk-testpmd is required for DPDK AT but was not found in PATH.'
[[ -c /dev/net/tun ]] || die '/dev/net/tun is required for DPDK AT.'
if (( EUID != 0 )); then
    sudo -n true 2>/dev/null || die 'Passwordless sudo is required for make check-dpdk.'
fi

printf 'ovs prepare: ok (OVS %s, DPDK %s)\n' "$ovs_ver" "$dpdk_ver"
