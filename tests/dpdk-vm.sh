#!/usr/bin/env bash
# Run with bash tests/dpdk-vm.sh. No Linux devices or root privileges needed.
set -euo pipefail
auto=$(cd "$(dirname "$0")/.." && pwd)
source "$auto/lib/dpdk.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
unset OVS_DPDK_HUGEPAGE_MB DPDK_EAL_OPTIONS DPDK_PCI_ADDR
die() { echo "$*" >&2; exit 1; }

# Request missing packages by name even if the installed build left the repo.
(
    pkg_mgr=yum
    rpm() {
        [[ $2 == --qf ]] || return 0
        case $4 in
            dpdk)       [[ -n ${runtime:-} ]] && printf '%s' "$runtime" ;;
            dpdk-devel) [[ -n ${devel:-} ]] && printf '%s' "$devel" ;;
            *) return 1 ;;
        esac
    }
    as_root() { printf '%s\n' "$*" >> installs; }
    runtime= devel=
    dpdk_install_rpms
    grep -Fxq 'yum install -y dpdk dpdk-devel' installs
    runtime=23.11-3.20251124.es9_1
    dpdk_install_rpms
    grep -Fxq 'yum install -y dpdk-devel' installs
    devel=23.11-4.es9
    dpdk_install_rpms
    runtime= pkg_mgr=dnf dpdk_install_rpms
    grep -Fxq 'dnf install -y dpdk' installs
    if (runtime=24.11-1 dpdk_install_rpms) 2>/dev/null; then die 'wrong DPDK version'; fi
    [[ $(wc -l < installs) -eq 3 ]]
)
echo 'PASS: unversioned RPM installation, reuse and DPDK series validation'

# Simulate kernel state, including an existing partly-used hugepage pool.
mkdir -p proc
meminfo() {
    printf 'MemTotal: 8192000 kB\nHugepagesize: 2048 kB\nHugePages_Free: %s\nHugePages_Rsvd: %s\nMemAvailable: %s kB\n' \
        "$1" "$2" "$3" > proc/meminfo
}
pool0=$tmp/sys/devices/system/node/node0/hugepages/hugepages-2048kB
pool1=$tmp/sys/devices/system/node/node1/hugepages/hugepages-2048kB
mkdir -p "$pool0" "$pool1"
echo 0 > "$pool0/nr_hugepages"
echo 0 > "$pool0/free_hugepages"
echo 100 > "$pool1/nr_hugepages"
echo 90 > "$pool1/free_hugepages"
findmnt() { [[ -f mounted ]] && echo '/dev/hugepages rw,pagesize=2M'; }
stat() { echo 2097152; }
as_root() {
    echo "$*" >> actions
    case $1 in
        mkdir) [[ $* == 'mkdir -p /dev/hugepages' ]] ;;
        mount) [[ $* == 'mount -t hugetlbfs -o pagesize=2048K none /dev/hugepages' ]] && touch mounted ;;
        tee)
            [[ $2 == "$tmp"/sys/*/nr_hugepages ]] || die "unexpected write to $2"
            local dir=${2%/*} value used
            read -r value
            used=$(( $(cat "$2") - $(cat "$dir/free_hugepages") ))
            echo "$value" > "$2"
            echo "$(( value - used - ${shortfall:-0} ))" > "$dir/free_hugepages"
            ;;
        *) die "unexpected command $*" ;;
    esac
}

meminfo 3072 0 10000000
[[ $(dpdk_hugepage_mb "$tmp") == 2048 ]]
OVS_DPDK_HUGEPAGE_MB=3072
dpdk_prepare_hugepages "$tmp"
[[ $(cat "$pool0/nr_hugepages") == 1536 && $(cat "$pool1/nr_hugepages") == 1546 ]]
[[ $(wc -l < actions) -eq 4 ]]
: > actions
dpdk_prepare_hugepages "$tmp"
OVS_DPDK_HUGEPAGE_MB=512 dpdk_prepare_hugepages "$tmp"
[[ ! -s actions ]] || die 'repeated prepare changed VM state'
echo 'PASS: mount, NUMA allocation, reuse and no shrinking'

expect_failure() {
    local expected=$1
    if ( dpdk_prepare_hugepages "$tmp" ) > result 2>&1; then die "expected $expected"; fi
    grep -q "$expected" result || { cat result; die "missing $expected"; }
}
OVS_DPDK_HUGEPAGE_MB=0 expect_failure 'positive integer'
meminfo 3072 4 10000000
expect_failure 'unreserved'
meminfo 3072 0 1
OVS_DPDK_HUGEPAGE_MB=3073 expect_failure 'Increase VM RAM'
[[ ! -s actions ]]
meminfo 3072 0 10000000
shortfall=1 OVS_DPDK_HUGEPAGE_MB=3073 expect_failure 'Insufficient hugepages'
echo 'PASS: invalid size, reserved pages, RAM and partial allocation'

# Run the real case script from a separate OVS working directory.
mkdir -p bin rpm/rpmbuild tests utilities
touch rpm/rpmbuild/ovs-3.4.2.rpm
echo '#define DPDK_NETDEV 1' > config.h
cat > Makefile <<'MK'
AUTOTEST_PATH = utilities
check check-dpdk:
	@echo "$@|$$LC_ALL|$$DPDK_EAL_OPTIONS|$${DPDK_PCI_ADDR-unset}" >> calls
	@if test "$@" = check && test -e main-failed; then exit 1; fi
	@if test "$@" = check-dpdk; then \
	  result=ok; if test -e all-skipped; then result=skipped; fi; \
	  echo "1. OVS-DPDK - EAL init (system-dpdk.at:43): $$result" > tests/system-dpdk-testsuite.log; \
	  export PATH="$(AUTOTEST_PATH):$$PATH"; \
	  dpdk-testpmd --socket-mem=512,512 -- --socket-mem=512 >> args; \
	  OVS_RUNDIR=$$PWD/tests ovs-vsctl --no-wait init >> init; \
	fi
MK
cat > utilities/ovs-vsctl <<'SH'
#!/bin/bash
echo "$*"
SH
cat > bin/dpdk-testpmd <<'SH'
#!/bin/bash
echo "$*"
SH
cat > bin/sudo <<'SH'
#!/bin/bash
[[ $1 == -n && $2 == -E ]] || exit 1
shift 2
exec env -i "$@"
SH
cat > bin/python3 <<'SH'
#!/bin/bash
exec "$REAL_PYTHON" -c 'import os, sys; os.sched_getaffinity = lambda _: {2, 6}; exec(sys.stdin.read())'
SH
chmod +x bin/* utilities/ovs-vsctl
export REAL_PYTHON
REAL_PYTHON=$(command -v python3)
export PATH="$tmp/bin:$PATH"
export OVS_DPDK_HUGEPAGE_MB=2048
DPDK_PCI_ADDR='' bash "$auto/30-case.sh"
grep -Fxq -- '--socket-mem=192,192 -- --socket-mem=512 --total-num-mbufs=32768' args
grep -Fxq -- '--no-wait init -- set Open_vSwitch . other_config:n-mempool-mbufs=65536' init
grep -q '^check|' calls
grep -Fxq 'check-dpdk|C|--lcores 0@2,1@6,2@2,3@6,4@2|unset' calls
OVS_DPDK_HUGEPAGE_MB=4096 DPDK_EAL_OPTIONS='-l 1-5' DPDK_PCI_ADDR=0000:03:00.0 bash "$auto/30-case.sh"
grep -Fxq -- '--socket-mem=512,512 -- --socket-mem=512' args
grep -Fxq -- '--no-wait init' init
grep -Fxq 'check-dpdk|C|-l 1-5|0000:03:00.0' calls
touch main-failed
if bash "$auto/30-case.sh" > result 2>&1; then die 'lost make check failure'; fi
grep -q 'continuing with DPDK AT' result
tail -1 calls | grep -q '^check-dpdk|'
mv main-failed all-skipped
if bash "$auto/30-case.sh" > result 2>&1; then die 'allowed all skips'; fi
grep -q 'No DPDK test passed' result
echo '199. conntrack - DNAT (system-traffic.at:8575): ok' > traffic.log
dpdk_verify_results traffic.log
printf 'case:\n\t@echo "case|$$LC_ALL|$$DPDK_EAL_OPTIONS|$${DPDK_PCI_ADDR-unset}" >> calls\n' >> Makefile
DPDK_EAL_OPTIONS='-l 0-4' bash "$auto/30-case.sh"
grep -Fxq 'case|C|-l 0-4|unset' calls
[[ $(wc -l < calls) -eq 9 ]]
mv all-skipped unused
mv rpm artifacts
bash "$auto/30-case.sh" --dpdk-only
[[ $(wc -l < calls) -eq 10 ]]
tail -1 calls | grep -q '^check-dpdk|'
echo 'PASS: DPDK-only and default stages, CPU affinity, EAL and PCI overrides, skip detection'
