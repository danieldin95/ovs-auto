#!/usr/bin/env bash
# 阶段：post（EXIT trap 保证执行；失败只告警，不覆盖主结果）
# 收集测试与打包证据位置；不要在这里改变主结果。
set -euo pipefail

for log in tests/testsuite.log tests/system-dpdk-testsuite.log; do
    if [[ -f $log ]]; then
        echo "==> $log"
        tail -n 5 "$log" || true
    fi
done

for dir in tests/testsuite.dir tests/system-dpdk-testsuite.dir; do
    if [[ -d $dir ]]; then
        echo "artifacts: $dir"
    fi
done

if [[ -d rpm/rpmbuild ]]; then
    echo '==> RPM artifacts under rpm/rpmbuild'
    find rpm/rpmbuild -type f \( -name '*.rpm' -o -name '*.src.rpm' \) | sort || true
fi
