# OVS `.star/auto/` 阶段脚本模板

面向 **OVS 3.4.2 / DPDK 23.11** 的项目级 start-auto 阶段脚本，结构对应
`docs/automation/templates/star-auto/`。按阶段拆分，平台按文件名顺序执行。

## 复制到 OVS 仓库

```bash
mkdir -p <ovs-repo>/.star/auto
cp -R docs/automation/templates/start-auto-ovs/. <ovs-repo>/.star/auto/
chmod +x <ovs-repo>/.star/auto/*.sh
```

创建 LightStar 项目环境时把 `postCreate` 留空，平台会自动扫描
`<repo>/.star/auto/`；脚本工作目录是项目仓库根目录。也可以把 `.star/auto/`
放进独立自动化仓库，通过 `project.auto` / CLI `--auto-url` 引用，两种模式共用
这组脚本。

## 阶段文件

| 文件 | 作用 |
| --- | --- |
| [`10-prepare.sh`](10-prepare.sh) | 检查环境：Linux x86_64、源码版本 3.4.2（2.16.2 直接拒绝）、DPDK 23.11、hugepages、`dpdk-testpmd`、`/dev/net/tun`、免密 sudo |
| [`20-build.sh`](20-build.sh) | 需要时执行 `./boot.sh` 和 `./configure --with-dpdk=shared`，再 `make -j$(nproc)`，并校验产物为 OVS 3.4.2 + DPDK 23.11 |
| [`30-case.sh`](30-case.sh) | 运行 `make check` 与全量 `make check-dpdk`；退出码即业务结果 |
| [`90-post.sh`](90-post.sh) | 打印测试日志尾部与产物目录，不改变主结果 |

阶段退出码语义与通用模板一致：`prepare`/`build` 非 0 → 环境 failed；
`case` 非 0 → 业务失败、环境保持 ready；`post` 失败只告警。

## 前置条件

- Linux x86_64，root 或可免交互 sudo；
- OVS 源码 `configure.ac` 中 `m4_define([ver], [3.4.2])`；
- `pkg-config --modversion libdpdk` 为 `23.11.x`；
- `make`、`cc`、`python3`、`nproc`，以及需要重新生成 `configure` 时的
  `autoreconf`、`automake`、`libtoolize`；
- DPDK AT 需要：`HugePages_Free > 0`、`dpdk-testpmd` 在 `PATH`、
  `/dev/net/tun` 存在。

阶段脚本只检查，不安装宿主机依赖，也不修改共享机的 hugepages / 网卡绑定等配置。
平台默认超时为 prepare 30 分钟、build 60 分钟、case 4 小时，可用
`LIGHTSTAR_TIMEOUT_<STAGE>` 调整。

## 可覆盖的环境变量

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `OVS_CONFIGURE_FLAGS` | `--with-dpdk=shared` | `configure` 参数 |
| `OVS_BUILD_JOBS` | `nproc` | `make -j` 并行数 |

## 测试证据

- 主套件日志：`tests/testsuite.log`、`tests/testsuite.dir/`
- DPDK AT 日志：`tests/system-dpdk-testsuite.log`、`tests/system-dpdk-testsuite.dir/`

## 边界

该模板仅用于 OVS 源码构建与 UT/AT 验证；目标环境升级包必须在 `192.168.236.139`
制作 SRPM，再在目标环境构建 RPM 升级，不能用本模板的构建产物替代。
