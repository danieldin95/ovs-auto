#!/usr/bin/env bash
# 阶段：build（失败 = 环境 failed）
# 非 RedHat：源码构建 OVS 3.4.2（DPDK 23.11），并校验产物不是 --disable-dpdk 构建。
# RedHat 系：执行 RPM 打包流程（make rpm-fedora / rpm-fedora-kmod）。
set -euo pipefail

die() { printf 'ovs build: %s\n' "$*" >&2; exit 1; }

# Detect the package manager directly instead of parsing /etc/os-release.
is_redhat=0
if command -v yum >/dev/null 2>&1 || command -v dnf >/dev/null 2>&1; then
    is_redhat=1
elif command -v apt-get >/dev/null 2>&1 || command -v apt >/dev/null 2>&1; then
    is_redhat=0
fi

needs_boot=0
if [[ ! -x ./configure ]]; then
    needs_boot=1
else
    if [[ configure.ac -nt ./configure || Makefile.am -nt ./configure ]]; then
        needs_boot=1
    fi
    if [[ -d m4 ]]; then
        newer_m4=$(find m4 -name '*.m4' -newer ./configure -print -quit)
        if [[ -n $newer_m4 ]]; then
            needs_boot=1
        fi
    fi
fi

if (( needs_boot )); then
    for tool in autoreconf automake libtoolize; do
        command -v "$tool" >/dev/null || die "Missing prerequisite: $tool (needed to regenerate configure)"
    done
    echo '==> Regenerating autotools files (./boot.sh)'
    ./boot.sh
fi

need_configure=0
if (( needs_boot )); then
    need_configure=1
fi
if [[ ! -f config.h || ! -f Makefile ]]; then
    need_configure=1
fi
if [[ -f config.h ]] && ! grep -q '^#define DPDK_NETDEV 1' config.h; then
    # 工作区可能残留旧的 --disable-dpdk 构建，必须重新配置。
    need_configure=1
fi

if (( need_configure )); then
    configure_flags=${OVS_CONFIGURE_FLAGS:-"--with-dpdk=shared"}
    read -r -a configure_args <<< "$configure_flags"
    echo "==> ./configure $configure_flags"
    ./configure "${configure_args[@]}"
fi

if (( is_redhat )); then
    echo '==> make rpm-fedora RPMBUILD_OPT="--without check"'
    make rpm-fedora RPMBUILD_OPT="--without check"

    if grep -q '^rpm-fedora-kmod:' Makefile; then
        echo '==> make rpm-fedora-kmod RPMBUILD_OPT="--with dpdk --without check"'
        make rpm-fedora-kmod RPMBUILD_OPT="--with dpdk --without check"
    else
        # 当前 OVS 3.4.2 树只有 rpm-fedora 目标；用它的 DPDK 形态作为等价构建。
        echo '==> rpm-fedora-kmod target not found; make rpm-fedora RPMBUILD_OPT="--with dpdk --without check"'
        make rpm-fedora RPMBUILD_OPT="--with dpdk --without check"
    fi

    echo 'RedHat RPM build finished'
    exit 0
fi

jobs=${OVS_BUILD_JOBS:-$(nproc)}
echo "==> make -j$jobs"
make -j"$jobs"

# 构建产物必须真的是 OVS 3.4.2 + DPDK 23.11。
built_version=$(./vswitchd/ovs-vswitchd --version 2>&1) || die 'cannot execute ./vswitchd/ovs-vswitchd --version'
first_line=${built_version%%$'\n'*}
[[ $first_line == *"Open vSwitch) 3.4.2"* ]] || die "OVS version mismatch: $first_line"
[[ $built_version == *"DPDK 23.11"* ]] || die "build is not linked against DPDK 23.11: $first_line"
printf '%s\n' "$first_line"
