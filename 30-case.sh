#!/usr/bin/env bash
# 阶段：case（退出码 = 业务结果；非 0 只标记用例失败，环境保持 ready）
# RedHat 系先校验 RPM/SRPM 产物；之后两种环境都优先执行仓库提供的
# `make case` 目标，没有该目标时运行 OVS 主测试套件与全量 DPDK Autotest 套件。
set -euo pipefail
export PATH="$PATH:/usr/sbin:/sbin"

die() { printf 'ovs case: %s\n' "$*" >&2; exit 1; }
source "$(dirname "${BASH_SOURCE[0]}")/lib/dpdk.sh"

# Detect the package manager directly instead of parsing /etc/os-release.
is_redhat=0
if command -v dnf >/dev/null 2>&1 || command -v yum >/dev/null 2>&1; then
    is_redhat=1
elif command -v apt-get >/dev/null 2>&1 || command -v apt >/dev/null 2>&1; then
    is_redhat=0
fi

check_dpdk_build() {
    if [[ ! -f config.h ]] || ! grep -q '^#define DPDK_NETDEV 1' config.h; then
        die 'current build is not configured with --with-dpdk; run 20-build.sh first.'
    fi
}

run_dpdk_suite() {
    dpdk_case_env
    dpdk_check_args
    echo '==> make check-dpdk'
    if (( EUID == 0 )); then
        LC_ALL=C make "${dpdk_make_args[@]}"
    else
        sudo -n -E env "PATH=$PATH" LC_ALL=C "DPDK_EAL_OPTIONS=$DPDK_EAL_OPTIONS" \
            ${OVS_TESTPMD_BIN:+"OVS_TESTPMD_BIN=$OVS_TESTPMD_BIN"} \
            ${DPDK_PCI_ADDR:+"DPDK_PCI_ADDR=$DPDK_PCI_ADDR"} make "${dpdk_make_args[@]}"
    fi
    # Autotest exits successfully even if every test was skipped.
    dpdk_verify_results tests/system-dpdk-testsuite.log
}

# Manual verification in an existing DPDK build. LightStar runs without arguments.
if [[ ${1:-} == --dpdk-only ]]; then
    check_dpdk_build
    run_dpdk_suite
    exit 0
fi

if (( is_redhat )); then
    artifacts=$(find rpm/rpmbuild -type f \( -name '*.rpm' -o -name '*.src.rpm' \) 2>/dev/null | sort || true)
    [[ -n $artifacts ]] || die 'no RPM/SRPM artifacts found under rpm/rpmbuild; run 20-build.sh first.'

    found=0
    while IFS= read -r artifact; do
        [[ -n $artifact ]] || continue
        echo "artifact: $artifact"
        if [[ $artifact == *3.4.2* ]]; then
            found=1
        fi
    done <<<"$artifacts"
    [[ $found == 1 ]] || die 'no OVS 3.4.2 RPM/SRPM artifact found.'
    echo 'ovs case: RedHat RPM packaging verified'
fi

if make -n case >/dev/null 2>&1; then
    dpdk_case_env
    echo '==> make case'
    LC_ALL=C make case
    exit 0
fi

check_dpdk_build
echo '==> make check'
check_rc=0
make check || check_rc=$?
if (( check_rc )); then
    echo "ovs case: make check failed (rc=$check_rc), continuing with DPDK AT." >&2
fi
run_dpdk_suite
exit "$check_rc"
