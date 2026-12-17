# OVS `.star/auto/` 阶段脚本模板

面向 **OVS 3.4.2 / DPDK 23.11** 的项目级 start-auto 阶段脚本，结构对应
`docs/automation/templates/star-auto/`。按阶段拆分，平台按文件名顺序执行。
支持 RedHat 系环境的 RPM 打包流程，以及 Debian/Ubuntu 等环境的源码构建与 UT 流程。

## 复制到 OVS 仓库

```bash
# 在 ovs-auto 仓库根目录执行
: "${OVS_REPO:?请先把 OVS_REPO 设为 OVS 源码目录}"
mkdir -p "$OVS_REPO/.star/auto"
cp -R ./*.sh lib "$OVS_REPO/.star/auto/"
```

创建 LightStar 项目环境时把 `postCreate` 留空，平台会自动扫描
`<repo>/.star/auto/`；脚本工作目录是项目仓库根目录。也可以把 `.star/auto/`
放进独立自动化仓库，通过 `project.auto` / CLI `--auto-url` 引用，两种模式共用
这组脚本。

## 阶段文件

| 文件 | 作用 |
| --- | --- |
| [`10-prepare.sh`](10-prepare.sh) | 检查 OVS 3.4.2、DPDK 23.11，RedHat 下执行 RPM 依赖准备，两条路径都初始化 VM 的 DPDK 测试环境 |
| [`20-build.sh`](20-build.sh) | RedHat 下执行 `make rpm-fedora` / `make rpm-fedora-kmod`；其他环境执行 `./boot.sh`、`./configure --with-dpdk=shared`、`make -j$(nproc)` 并校验产物版本 |
| [`30-case.sh`](30-case.sh) | RedHat 下校验 3.4.2 的 RPM/SRPM 产物；两种环境都优先执行仓库的 `make case` 目标，没有该目标时运行 `make check` 与全量 `make check-dpdk` |
| [`90-post.sh`](90-post.sh) | 打印测试日志尾部、测试产物目录以及 RPM/SRPM 列表，不改变主结果 |

阶段退出码语义与通用模板一致：`prepare`/`build` 非 0 → 环境 failed；
`case` 非 0 → 业务失败、环境保持 ready；`post` 失败只告警。

## VM 内的 DPDK 初始化

两种构建流程共用 [`lib/dpdk.sh`](lib/dpdk.sh)。建议单 NUMA 节点的测试 VM
使用 4 个或更多 vCPU、至少 4 GiB 内存，使用 8 GiB 内存可保留套件原有的缓冲池配置。

1. `10-prepare.sh` 在 RedHat 系 VM 上按包名安装缺少的 `dpdk` 和 `dpdk-devel`。
   已有 `dpdk` 时只请求安装 `dpdk-devel`，由 `yum` 或 `dnf` 解析依赖。
   脚本检查 DPDK 23.11 系列，不限定 RPM 的发行号（release）。
   按需补齐 `dpdk-testpmd`、`ip`、
   `ping`、`ethtool`、`nc`、`netstat`、`tcpdump`、`curl` 等工具。
   缺少设备时加载 `tun` 和 `vhost_net`，检查 `/dev/net/tun` 和 `/dev/vhost-net`。
2. 复用匹配默认大页大小的可写 hugetlbfs，缺少时挂载到 `/dev/hugepages`。
   按 NUMA 节点补足空闲大页，并回读内核实际分配量。默认按 VM 总内存除以
   NUMA 节点数计算，每节点内存小于 6 GiB 时预留 2 GiB，否则预留 4 GiB。
   这些设置在 VM 重启后失效。重复运行不会缩减已有大页池。
3. `30-case.sh` 按当前进程允许的 CPU 为 testpmd 映射 5 个 lcore，
   供主线程和最多 4 个转发线程使用。CPU 不足时轮流复用。
   脚本在 case 阶段重新计算参数，适配 LightStar 每个阶段独立启动的方式。
4. 每节点大页预算小于 3584 MiB 时，[`lib/lowmem/dpdk.mk`](lib/lowmem/dpdk.mk)
   仅为直接执行的 `make check-dpdk` 调整 Autotest 的命令搜索路径。
   每个 testpmd 进程在每个节点预分配 192 MiB，使用 32768 个 mbuf，
   测试 OVSDB 初始化时配置 `other_config:n-mempool-mbufs=65536`。
   这给 5 个 testpmd 并发的 DNAT 场景和大 MTU 的 mempool 场景留出空间。

测试由 AT 启动独立的 OVSDB 和 ovs-vswitchd。初始化脚本不改写系统 OVS
配置、不重启服务、不绑定网卡，也不启用 VFIO 的 unsafe 模式。无可用 PCI
测试网卡时，依赖物理口的用例仍会跳过。

部分 23.11 RPM 缺少 mempool 用例依赖的 `net_null` 驱动。检测不到时
prepare 会提示，其他用例可继续执行。脚本不下载或编译 DPDK 源码，也不屏蔽
缺少驱动造成的测试失败。FTP/TFTP 用例另外依赖 `pyftpdlib`、`tftpy` 和 `lftp`。

在默认流程中，即使主套件失败也继续执行 `make check-dpdk`，并保留失败状态。
日志缺失或 DPDK 套件没有任何用例通过时，case 返回非零。
仓库自定义的 `make case` 沿用原入口，由该目标负责调度测试与结果判断。

## 在 VM 内单独验证 DPDK

在已执行 prepare 并完成 DPDK 构建的 OVS 源码目录，可直接运行以下命令。
`--dpdk-only` 跳过 RPM 产物校验和主套件，不改变平台无参数运行时的阶段顺序。

```bash
auto=${AUTO:-"$PWD/.star/auto"}
# 快速验证 EAL 初始化和 virtio-user Rx TSO，编号以当前分支为准
TESTSUITEFLAGS='1 2' bash "$auto/30-case.sh" --dpdk-only
# 全量 check-dpdk
bash "$auto/30-case.sh" --dpdk-only
```

## RedHat 系构建流程

默认使用 `yum` 和 `yum-utils`，找不到 `yum` 时使用 `dnf` 和 `dnf-plugins-core`。

- **prepare**：安装 `automake autoconf libtool rpm-build make` 及构建依赖插件。
  安装 `python3-sphinx groff libpcap-devel`（自动识别
  `powertools` / `crb` 仓库）；按需执行 `./boot.sh`、`./configure`，用
  `make rpm-fedora` 生成 `rpm/rpmbuild/SRPMS/*.src.rpm`（首次可能因缺少
  BuildRequires 在生成 SRPM 后停止），执行 `rpm -ivh` 安装该 SRPM，再对
  `~/rpmbuild/SPECS/openvswitch-fedora.spec` 运行 `yum-builddep -y`，缺少该命令时使用 `dnf builddep -y`。
- **build**：先按需执行 `./boot.sh` 和 `./configure`，然后执行
  `make rpm-fedora RPMBUILD_OPT="--without check"`，再执行
  `make rpm-fedora-kmod RPMBUILD_OPT="--with dpdk --without check"`。
  当前 OVS 3.4.2 树没有 `rpm-fedora-kmod` 目标时，退化为
  `make rpm-fedora RPMBUILD_OPT="--with dpdk --without check"`。
- **case**：RPM 构建使用 `--without check`，因此先校验 `rpm/rpmbuild` 下存在
  OVS 3.4.2 的 RPM/SRPM 产物；随后若仓库的 Makefile 提供 `case` 目标则执行
  `make case`，否则回退到源码测试 `make check` 与 `make check-dpdk`。
- **post**：列出 `rpm/rpmbuild` 下的 RPM/SRPM。

## 源码构建流程（非 RedHat）

- `10-prepare.sh` 在 apt 环境按需补齐构建工具、DPDK 23.11 开发包与测试工具，
  已装的其他版本会触发版本检查失败。软件源需提供 23.11 系列或预装对应版本。
- `20-build.sh` 执行 `make -j$(nproc)`，并用 `./vswitchd/ovs-vswitchd --version`
  确认产物是 OVS 3.4.2 + DPDK 23.11；
- `30-case.sh` 优先运行仓库的 `make case` 目标；没有时运行 `make check` 与全量 `make check-dpdk`。

## 前置条件

- Linux x86_64，root 或可免交互 sudo；
- OVS 源码 `configure.ac` 中 `m4_define([ver], [3.4.2])`；
- `pkg-config --modversion libdpdk` 为 `23.11.x`；
- RedHat 流程：`yum` 或 `dnf`、`rpmbuild`、可用的软件源；
- VM 内核支持 HugeTLB、TUN、vhost-net 和网络命名空间。

## 可覆盖的环境变量

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `OVS_CONFIGURE_FLAGS` | `--with-dpdk=shared` | `configure` 参数 |
| `OVS_BUILD_JOBS` | `nproc` | 源码构建 `make -j` 并行数 |
| `OVS_RHEL_EXTRA_REPO` | 自动探测 `powertools` / `crb` | RedHat 安装 sphinx/groff/libpcap-devel 时额外启用的仓库 |
| `OVS_DPDK_HUGEPAGE_MB` | 自动 | 每 NUMA 节点空闲大页目标，单位 MiB。覆盖时在所有阶段使用相同值 |
| `DPDK_EAL_OPTIONS` | 自动生成 `--lcores` | 传给 AT 中的 testpmd。AT 已指定 `--no-pci` 和 `--socket-mem` |
| `DPDK_PCI_ADDR` | AT 自动发现 | 可指定已绑定 DPDK 驱动的专用测试网卡 |

## 测试与打包证据

在 ovs-auto 根目录可运行 `bash tests/dpdk-vm.sh` 检查大页分配、重复执行、
低内存参数、sudo 传参和全跳过处理。测试使用临时目录，无需 root。

- 主套件日志：`tests/testsuite.log`、`tests/testsuite.dir/`
- DPDK AT 日志：`tests/system-dpdk-testsuite.log`、`tests/system-dpdk-testsuite.dir/`
- RPM/SRPM：`rpm/rpmbuild/RPMS/`、`rpm/rpmbuild/SRPMS/`

## 边界

该模板仅用于 OVS 源码/打包构建与 UT/AT 验证；目标环境升级包必须在
`192.168.236.139` 制作 SRPM，再在目标环境构建 RPM 升级，不能用本模板的构建产物替代。
