#!/usr/bin/env bash
# 阶段：case（退出码 = 业务结果；非 0 只标记用例失败，环境保持 ready）
# RedHat 系先校验 RPM/SRPM 产物；之后两种环境都优先执行仓库提供的
# `make case` 目标，没有该目标时运行 OVS 主测试套件与全量 DPDK Autotest 套件。
set -euo pipefail

die() { printf 'ovs case: %s\n' "$*" >&2; exit 1; }

# Detect the package manager directly instead of parsing /etc/os-release.
is_redhat=0
if command -v dnf >/dev/null 2>&1 || command -v yum >/dev/null 2>&1; then
    is_redhat=1
elif command -v apt-get >/dev/null 2>&1 || command -v apt >/dev/null 2>&1; then
    is_redhat=0
fi

run_case_suite() {
    # Some OVS trees (company forks or test wrappers) provide a case target.
    # Use it when present; stock OVS only has check / check-dpdk.
    if make -n case >/dev/null 2>&1; then
        echo '==> make case'
        make case
        return
    fi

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
}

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
    run_case_suite
    exit 0
fi

run_case_suite
