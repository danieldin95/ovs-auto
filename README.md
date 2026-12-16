# OVS `.star/auto/` 阶段脚本模板

面向 **OVS 3.4.2 / DPDK 23.11** 的项目级 start-auto 阶段脚本，结构对应
`docs/automation/templates/star-auto/`。按阶段拆分，平台按文件名顺序执行。
支持 RedHat 系环境的 RPM 打包流程，以及 Debian/Ubuntu 等环境的源码构建与 UT 流程。

## 复制到 OVS 仓库

```bash
mkdir -p <ovs-repo>/.star/auto
cp -R docs/automation/ovs-auto/. <ovs-repo>/.star/auto/
chmod +x <ovs-repo>/.star/auto/*.sh
```

创建 LightStar 项目环境时把 `postCreate` 留空，平台会自动扫描
`<repo>/.star/auto/`；脚本工作目录是项目仓库根目录。也可以把 `.star/auto/`
放进独立自动化仓库，通过 `project.auto` / CLI `--auto-url` 引用，两种模式共用
这组脚本。

## 阶段文件

| 文件 | 作用 |
| --- | --- |
| [`10-prepare.sh`](10-prepare.sh) | 公共版本门禁（OVS 3.4.2、拒绝 2.16.2、DPDK 23.11）；RedHat 下安装 RPM 构建依赖并执行 `yum-builddep`，其他环境检查源码构建/UT 前置条件 |
| [`20-build.sh`](20-build.sh) | RedHat 下执行 `make rpm-fedora` / `make rpm-fedora-kmod`；其他环境执行 `./boot.sh`、`./configure --with-dpdk=shared`、`make -j$(nproc)` 并校验产物版本 |
| [`30-case.sh`](30-case.sh) | RedHat 下校验 3.4.2 的 RPM/SRPM 产物；两种环境都优先执行仓库的 `make case` 目标，没有该目标时运行 `make check` 与全量 `make check-dpdk` |
| [`90-post.sh`](90-post.sh) | 打印测试日志尾部、测试产物目录以及 RPM/SRPM 列表，不改变主结果 |

阶段退出码语义与通用模板一致：`prepare`/`build` 非 0 → 环境 failed；
`case` 非 0 → 业务失败、环境保持 ready；`post` 失败只告警。

## RedHat 系构建流程

按本次整理的构建脚本归类：

- **prepare**：`dnf`/`yum` 安装 `automake autoconf libtool rpm-build make` 及
  `yum-builddep` 所需插件；安装 `python3-sphinx groff libpcap-devel`（自动识别
  `powertools` / `crb` 仓库）；按需执行 `./boot.sh`、`./configure`，用
  `make rpm-fedora` 生成 `rpm/rpmbuild/SRPMS/*.src.rpm`（首次可能因缺少
  BuildRequires 在生成 SRPM 后停止），执行 `rpm -ivh` 安装该 SRPM，再对
  `~/rpmbuild/SPECS/openvswitch-fedora.spec` 运行 `yum-builddep -y`。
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

- `10-prepare.sh` 检查 OVS 3.4.2、DPDK 23.11、`dpdk-testpmd`、hugepages、
  `/dev/net/tun` 和免密 sudo；
- `20-build.sh` 执行 `make -j$(nproc)`，并用 `./vswitchd/ovs-vswitchd --version`
  确认产物是 OVS 3.4.2 + DPDK 23.11；
- `30-case.sh` 优先运行仓库的 `make case` 目标；没有时运行 `make check` 与全量 `make check-dpdk`。

## 前置条件

- Linux x86_64，root 或可免交互 sudo；
- OVS 源码 `configure.ac` 中 `m4_define([ver], [3.4.2])`；
- `pkg-config --modversion libdpdk` 为 `23.11.x`；
- RedHat 流程：`dnf` 或 `yum`、`rpmbuild`、可用的软件源；
- 源码流程：`make`、`cc`、`python3`、`nproc`，需要重新生成 `configure` 时的
  `autoreconf`、`automake`、`libtoolize`，以及 DPDK AT 的
  `HugePages_Free > 0`、`dpdk-testpmd`、`/dev/net/tun`。

## 可覆盖的环境变量

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `OVS_CONFIGURE_FLAGS` | `--with-dpdk=shared` | `configure` 参数 |
| `OVS_BUILD_JOBS` | `nproc` | 源码构建 `make -j` 并行数 |
| `OVS_RHEL_EXTRA_REPO` | 自动探测 `powertools` / `crb` | RedHat 安装 sphinx/groff/libpcap-devel 时额外启用的仓库 |

## 测试与打包证据

- 主套件日志：`tests/testsuite.log`、`tests/testsuite.dir/`
- DPDK AT 日志：`tests/system-dpdk-testsuite.log`、`tests/system-dpdk-testsuite.dir/`
- RPM/SRPM：`rpm/rpmbuild/RPMS/`、`rpm/rpmbuild/SRPMS/`

## 边界

该模板仅用于 OVS 源码/打包构建与 UT/AT 验证；目标环境升级包必须在
`192.168.236.139` 制作 SRPM，再在目标环境构建 RPM 升级，不能用本模板的构建产物替代。
