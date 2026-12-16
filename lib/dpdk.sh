# Bash helpers for OVS 3.4.2 check-dpdk. The stage supplies die and as_root.

dpdk_install_rpms() {
    # Use only enabled guest repositories. Match an already installed build
    # exactly, as RPM releases of the same DPDK version can differ in patches.
    local pkg installed version='23.11*'
    local -a missing=()
    for pkg in dpdk dpdk-devel; do
        if installed=$(rpm -q --qf '%{VERSION}-%{RELEASE}' "$pkg"); then
            [[ $installed =~ ^23\.11[.-] ]] ||
                die "Expected $pkg 23.11, found $installed."
            [[ $version == '23.11*' || $version == "$installed" ]] ||
                die "Mismatched dpdk and dpdk-devel RPMs: $version and $installed."
            version=$installed
        else
            missing+=("$pkg")
        fi
    done
    if (( ${#missing[@]} )); then
        echo "==> Installing ${missing[*]} ($version) from enabled $pkg_mgr repositories"
        as_root "$pkg_mgr" install -y "${missing[@]/%/-$version}"
    fi
    rpm -q dpdk dpdk-devel
}

dpdk_install_tools() {
    local tool pkg version rpm_pkg deb_pkg
    local -a missing=() tools=()
    version=$(pkg-config --modversion libdpdk 2>/dev/null || true)
    [[ -z $version || $version =~ ^23\.11(\.|$) ]] ||
        die "DPDK 23.11 is required, found $version."

    # Some distributions ship testpmd in a separate package.
    while read -r tool rpm_pkg deb_pkg; do
        tools+=("$tool")
        command -v "$tool" >/dev/null && continue
        if (( is_redhat )); then pkg=$rpm_pkg; else pkg=$deb_pkg; fi
        missing+=("$pkg")
    done <<'TOOLS'
dpdk-testpmd /usr/bin/dpdk-testpmd dpdk-dev=23.11*
ip iproute iproute2
ping iputils iputils-ping
ethtool ethtool ethtool
which which debianutils
nc nmap-ncat netcat-openbsd
netstat net-tools net-tools
tcpdump tcpdump tcpdump
curl curl curl
lscpu util-linux util-linux
findmnt util-linux util-linux
modprobe kmod kmod
mount util-linux mount
TOOLS
    if (( ! is_redhat )) && command -v apt-get >/dev/null; then
        if ! command -v cc >/dev/null || ! command -v make >/dev/null; then
            missing+=(build-essential)
        fi
        command -v python3 >/dev/null || missing+=(python3)
        command -v pkg-config >/dev/null || missing+=(pkg-config)
        if [[ ! -x ./configure ]] && { ! command -v autoreconf >/dev/null ||
            ! command -v automake >/dev/null || ! command -v libtoolize >/dev/null; }; then
            missing+=(autoconf automake libtool)
        fi
        [[ -n $version ]] || missing+=('libdpdk-dev=23.11*')
    fi
    if (( ${#missing[@]} )); then
        echo "==> Installing DPDK test prerequisites: ${missing[*]}"
        if (( is_redhat )); then
            as_root "$pkg_mgr" install -y "${missing[@]}"
        elif command -v apt-get >/dev/null; then
            as_root apt-get update
            as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${missing[@]}"
        else
            die "Install missing DPDK test prerequisites: ${missing[*]}"
        fi
    fi
    for tool in "${tools[@]}"; do
        command -v "$tool" >/dev/null || die "Missing DPDK test prerequisite: $tool"
    done
}

dpdk_mount_hugetlbfs() {
    local size_kb=$1 path opts
    while read -r path opts; do
        [[ ,$opts, == *,rw,* ]] || continue
        if [[ $(stat -f -c %S "$path") == "$((size_kb * 1024))" ]]; then
            echo "==> Reusing hugetlbfs at $path"
            return
        fi
    done < <(findmnt -rn -t hugetlbfs -o TARGET,OPTIONS)
    path=/dev/hugepages
    if findmnt -rn --mountpoint "$path" >/dev/null; then
        die "$path is already mounted without a writable $size_kb kB hugetlbfs."
    fi
    echo "==> Mounting hugetlbfs at $path"
    as_root mkdir -p "$path"
    as_root mount -t hugetlbfs -o "pagesize=${size_kb}K" none "$path"
}

dpdk_hugepage_mb() {
    # Compute the same budget in prepare and case, even after reservation.
    local mb=${OVS_DPDK_HUGEPAGE_MB:-}
    if [[ -z $mb ]]; then
        local nodes=("${1:-}"/sys/devices/system/node/node[0-9]*)
        mb=$(awk -v n="${#nodes[@]}" '/^MemTotal:/ {print ($2/n >= 6*1024*1024 ? 4096 : 2048)}' "${1:-}/proc/meminfo")
    fi
    [[ $mb =~ ^[1-9][0-9]{0,7}$ ]] || die 'OVS_DPDK_HUGEPAGE_MB must be a positive integer.'
    echo "$mb"
}

dpdk_prepare_hugepages() {
    local mb kb target pool total free need available
    local root=${1:-} meminfo=${1:-}/proc/meminfo
    local -a pools
    mb=$(dpdk_hugepage_mb "$root") || exit 1
    kb=$(awk '/^Hugepagesize:/ {print $2}' "$meminfo")
    [[ $kb =~ ^[1-9][0-9]*$ ]] || die 'VM kernel does not report Hugepagesize.'
    target=$(( (mb * 1024 + kb - 1) / kb ))
    pools=("$root"/sys/devices/system/node/node[0-9]*/hugepages/hugepages-"${kb}kB")
    if [[ ! -d ${pools[0]} ]]; then
        pools=("$root/sys/kernel/mm/hugepages/hugepages-${kb}kB")
    fi
    dpdk_mount_hugetlbfs "$kb"
    for pool in "${pools[@]}"; do
        [[ -r $pool/free_hugepages ]] || die "Missing hugepage pool: $pool"
        read -r free < "$pool/free_hugepages"
        read -r total < "$pool/nr_hugepages"
        if (( free < target )); then
            need=$((target - free))
            available=$(awk '/^MemAvailable:/ {print $2}' "$meminfo")
            (( need * kb < available )) ||
                die "$pool needs $((need * kb / 1024)) MiB more, VM has $((available / 1024)) MiB available. Increase VM RAM or adjust OVS_DPDK_HUGEPAGE_MB."
            echo "==> Growing $pool from $total to $((total + need)) pages"
            echo "$((total + need))" | as_root tee "$pool/nr_hugepages" >/dev/null
            # Linux may accept the write but allocate only part of the request.
            read -r free < "$pool/free_hugepages"
        fi
        echo "==> $pool: $free free, $target required"
        (( free >= target )) || die "Insufficient hugepages in $pool. Check VM RAM and fragmentation."
    done
    awk '/^HugePages_Free:/ {f=$2} /^HugePages_Rsvd:/ {r=$2}
         END {exit (f-r < required)}' required="$((target * ${#pools[@]}))" "$meminfo" ||
        die 'Insufficient unreserved hugepages for check-dpdk.'
}

dpdk_prepare_vm() {
    if [[ ! -c /dev/net/tun ]]; then
        as_root modprobe tun || die 'Cannot load tun in this VM.'
    fi
    if [[ ! -c /dev/vhost-net ]]; then
        as_root modprobe vhost_net || die 'Cannot load vhost_net in this VM.'
    fi
    [[ -c /dev/net/tun && -c /dev/vhost-net ]] ||
        die 'DPDK AT requires /dev/net/tun and /dev/vhost-net in the VM.'
    # net_null is optional for the suite and required by the mempool case.
    # Do not download external sources or replace the distribution's PMDs.
    local libdir
    libdir=$(pkg-config --variable=libdir libdpdk)
    if [[ ! -f test-deps/librte_net_null.so ]] &&
        ! compgen -G "$libdir/librte_net_null.so*" >/dev/null &&
        ! compgen -G "$libdir/dpdk-pmds/librte_net_null.so*" >/dev/null &&
        ! compgen -G "$libdir/dpdk/pmds-*/librte_net_null.so*" >/dev/null; then
        echo 'ovs prepare: net_null PMD not found. The mempool test may fail.' >&2
    fi
    dpdk_prepare_hugepages
}

dpdk_case_env() {
    # Stages run in separate processes. Export the options where make runs.
    local mapping
    if [[ -z ${DPDK_EAL_OPTIONS:-} ]]; then
        # The two-queue vhost test uses --nb-cores 4 plus one main lcore.
        mapping=$(python3 - <<'PY'
import os
cpus = sorted(os.sched_getaffinity(0))[-5:]
print(",".join("{}@{}".format(i, cpus[i % len(cpus)]) for i in range(5)))
PY
)
        DPDK_EAL_OPTIONS="--lcores $mapping"
    fi
    export DPDK_EAL_OPTIONS
    # An empty DPDK_PCI_ADDR disables OVS's automatic device discovery.
    if [[ -z ${DPDK_PCI_ADDR:-} ]]; then unset DPDK_PCI_ADDR; fi
    echo "==> DPDK_EAL_OPTIONS=$DPDK_EAL_OPTIONS DPDK_PCI_ADDR=${DPDK_PCI_ADDR:-auto}"
}

dpdk_check_args() {
    local mb wrapper
    dpdk_make_args=(check-dpdk)
    mb=$(dpdk_hugepage_mb)
    # ADD_VETH starts up to five testpmds, each preallocating 512 MiB
    # per node. Keep room for OVS on the 4 GiB VM.
    if (( mb < 3584 )); then
        wrapper=$(cd "$(dirname "${BASH_SOURCE[0]}")/lowmem" && pwd)
        [[ -x $wrapper/dpdk-testpmd && -x $wrapper/ovs-vsctl ]] ||
            die "Missing executable test wrappers in $wrapper."
        OVS_TESTPMD_BIN=$(type -P dpdk-testpmd) || die 'dpdk-testpmd is missing.'
        export OVS_TESTPMD_BIN
        dpdk_make_args+=(-f Makefile -f "$wrapper/dpdk.mk")
        echo '==> Small VM: testpmd 192 MiB/node, 32768 mbufs, OVS 65536 mbufs'
    fi
}

dpdk_verify_results() {
    local log=$1
    [[ -s $log ]] || die "Missing check-dpdk results: $log"
    # check-dpdk also runs system-traffic.at on the DPDK datapath.
    grep -Eq '^[0-9]+\. .* \(system-(dpdk|traffic)\.at:[0-9]+\): ok([[:space:]]|$)' "$log" ||
        die "No DPDK test passed. Check hugepages, devices and skipped tests in $log."
}
