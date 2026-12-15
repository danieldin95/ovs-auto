#!/usr/bin/env bash
# 阶段：prepare（失败 = 环境 failed）
# 普通项目脚本：平台只负责 cwd、超时和输出收集，不注入平台变量、不要求平台文件。
#
# RedHat 系（RHEL/CentOS/Fedora/Rocky/Alma/EasyStack 等）：安装 RPM 构建依赖并执行
#   yum-builddep，后续由 20-build.sh 走 RPM 打包流程。
# 其他 Linux（如 Debian/Ubuntu）：只检查源码构建/UT 所需环境，不安装依赖。
set -euo pipefail

die() { printf 'ovs prepare: %s\n' "$*" >&2; exit 1; }

[[ $(uname -s) == Linux ]] || die 'OVS automation requires Linux.'
[[ $(uname -m) == x86_64 ]] || die 'OVS automation requires x86_64.'

# 2.16.2 禁止在本环境构建/测试；在构建前先检查源码版本。
ovs_ver=$(sed -n 's/^m4_define(\[ver\], \[\([^]]*\)\]).*/\1/p' configure.ac | head -n 1)
[[ $ovs_ver == 3.4.2 ]] || die "OVS version must be 3.4.2, got '${ovs_ver:-unknown}' (OVS 2.16.2 is forbidden here)."

# Detect the package manager directly instead of parsing /etc/os-release.
is_redhat=0
if command -v dnf >/dev/null 2>&1 || command -v yum >/dev/null 2>&1; then
    is_redhat=1
elif command -v apt-get >/dev/null 2>&1 || command -v apt >/dev/null 2>&1; then
    is_redhat=0
fi

as_root() {
    if (( EUID == 0 )); then
        "$@"
    else
        sudo -n "$@"
    fi
}

if (( is_redhat )); then
    if (( EUID != 0 )); then
        sudo -n true 2>/dev/null || die 'Passwordless sudo is required to install RPM build dependencies.'
    fi

    if command -v dnf >/dev/null; then
        pkg_mgr=dnf
        plugin_pkg=dnf-plugins-core
    elif command -v yum >/dev/null; then
        pkg_mgr=yum
        plugin_pkg=yum-utils
    else
        die 'Neither dnf nor yum was found.'
    fi

    echo "==> $pkg_mgr install -y automake autoconf libtool rpm-build make $plugin_pkg"
    as_root "$pkg_mgr" install -y automake autoconf libtool rpm-build make "$plugin_pkg"

    # 用户脚本：yum --enablerepo=powertools install python3-sphinx groff libpcap-devel
    # 兼容 RHEL 8 (powertools) 与 RHEL 9 (crb)；也可用 OVS_RHEL_EXTRA_REPO 指定。
    repo_args=()
    if [[ -n ${OVS_RHEL_EXTRA_REPO:-} ]]; then
        repo_args=(--enablerepo="$OVS_RHEL_EXTRA_REPO")
    else
        repos=$("$pkg_mgr" repolist --all 2>/dev/null || true)
        if grep -qE '^powertools[[:space:]]' <<<"$repos"; then
            repo_args=(--enablerepo=powertools)
        elif grep -qE '^crb[[:space:]]' <<<"$repos"; then
            repo_args=(--enablerepo=crb)
        fi
    fi
    if (( ${#repo_args[@]} )); then
        echo "==> $pkg_mgr ${repo_args[*]} install -y python3-sphinx groff libpcap-devel"
        as_root "$pkg_mgr" "${repo_args[@]}" install -y python3-sphinx groff libpcap-devel
    else
        echo "==> $pkg_mgr install -y python3-sphinx groff libpcap-devel"
        as_root "$pkg_mgr" install -y python3-sphinx groff libpcap-devel
    fi

    # 用户脚本：yum-builddep ./rhel/openvswitch-fedora.spec
    # 新克隆的源码树通常只有 .spec.in，先生成临时 spec 再装 BuildRequires。
    spec=./rhel/openvswitch-fedora.spec
    tmp_spec=''
    if [[ ! -f $spec ]]; then
        [[ -f rhel/openvswitch-fedora.spec.in ]] || die 'rhel/openvswitch-fedora.spec.in not found.'
        # yum-builddep/dnf builddep only treats arguments ending in .spec (or
        # .src.rpm) as spec files; a bare mktemp path is looked up as a package.
        tmp_spec=$(mktemp --suffix=.spec)
        trap 'if [[ -n ${tmp_spec:-} ]]; then rm -f "$tmp_spec"; fi' EXIT
        sed -e 's/@VERSION@/0.0.1/' rhel/openvswitch-fedora.spec.in > "$tmp_spec"
        spec=$tmp_spec
    fi
    if command -v yum-builddep >/dev/null; then
        echo "==> yum-builddep $spec"
        as_root yum-builddep -y "$spec"
    elif command -v dnf >/dev/null; then
        echo "==> dnf builddep -y $spec"
        as_root dnf builddep -y "$spec"
    else
        die 'yum-builddep/dnf builddep not found; install yum-utils or dnf-plugins-core.'
    fi
fi

# 公共工具与 DPDK 版本门禁（RedHat 的 dpdk-devel 由 yum-builddep 安装）。
for tool in make cc pkg-config python3 nproc; do
    command -v "$tool" >/dev/null || die "Missing prerequisite: $tool"
done

dpdk_ver=$(pkg-config --modversion libdpdk 2>/dev/null || true)
[[ $dpdk_ver == 23.11* ]] || die "DPDK 23.11 is required (pkg-config libdpdk=${dpdk_ver:-not found})."

if (( is_redhat )); then
    command -v rpmbuild >/dev/null || die 'Missing prerequisite: rpmbuild'
    printf 'ovs prepare: ok (RedHat RPM flow, OVS %s, DPDK %s)\n' "$ovs_ver" "$dpdk_ver"
    exit 0
fi

# make check-dpdk 的前置条件（见 OVS 仓库 AGENTS.md）。
huge_free=$(awk '/^HugePages_Free:/ {print $2}' /proc/meminfo 2>/dev/null || true)
[[ ${huge_free:-0} -gt 0 ]] || die 'No free hugepages; DPDK AT requires hugepages to be configured.'
command -v dpdk-testpmd >/dev/null || die 'dpdk-testpmd is required for DPDK AT but was not found in PATH.'
[[ -c /dev/net/tun ]] || die '/dev/net/tun is required for DPDK AT.'
if (( EUID != 0 )); then
    sudo -n true 2>/dev/null || die 'Passwordless sudo is required for make check-dpdk.'
fi

printf 'ovs prepare: ok (source flow, OVS %s, DPDK %s)\n' "$ovs_ver" "$dpdk_ver"
