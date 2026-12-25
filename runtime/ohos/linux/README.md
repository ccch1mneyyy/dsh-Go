# runtime/ohos/linux

HarmonyOS 可选 App 内 Linux 客体运行时：基于嵌入 `libdsh_linux.so` 的 TinyEMU（RISC-V 64）与 Alpine minirootfs，提供隔离作业执行、工作区 9P 导出、代理控制与持久恢复。原生 C/N-API 绑定与补丁细节见 [native/README.md](native/README.md)。

## 组件分工

| 模块 | 职责 |
|---|---|
| `downloadLinuxBase` | 校验固定 HTTPS 归档（拒绝重定向与带凭据 URL，核长度与 SHA-256），使用 OH `node:http(s)` dispatcher 写入内容寻址缓存 `base.bin` |
| `owner.mjs` | `loadLinuxInstallationManifest` / `createLinuxInstallationOwner`：管理首次四盘安装（`bootstrap`/`archive`/`target.ext4`/`tools.block`）、`flock` 根锁、v2 `instance.json` 持久身份、`resume.cfg` 恢复与用户确认的 `discardLinuxInstallation` |
| `backend` | `createLinuxRuntimeBackend`：通过可信 `libdsh_linux.so` 与客体控制器通信，串行提交作业；显式 `close` 时客体须先对 `/` 执行 `syncfs` 并返回 `closed`（含 `rootfsSync: true`） |
| `LinuxControl` | HTTP 精确路由 `/dsh-go/v1/linux`（仅 `GET`/`POST`、禁 query，复用现有鉴权） |
| `process/linux-backend.mjs` | `CommandRouter` 路由适配：将虚拟 shell 中 `gh`、`python`/`python3`、`pip`/`pip3`、`linux <cmd>` 及插件进程转发到客体唯一作业通道 |

## 控制合同（`/dsh-go/v1/linux`，v1）

- **可信路径**：由唯一 `preload.mjs` 在插件加载前捕获 `DSH_GO_OHOS_LINUX_DIRECTORY`（`filesDir + '/linux-tools'`）、`DSH_GO_OHOS_NATIVE_LIBRARY_DIR` 与 `lockExclusive`，忽略后续 `env`/body 覆写。`GET` 纯只读，不探测磁盘、不联网、不加载原生库。
- **身份校验**：所有 `POST`（UTF-8 ≤ 64 KiB）须携带 `v: 1`、`instanceId`、`attemptId`（须与当前 `GET` 一致，否则 `409 ERR_OHOS_LINUX_STALE`）。
- **支持动作**：
  - `setEnabled`（`true`/`false`，返回 `202`）：首次开启加载六件资产清单执行安装或直接恢复；关闭立即停准入，取消并排空当前作业后走 `guest close` + 真实 `native join`，完成后 `restartRequired: true`（同进程不可重开，须重启 App）。
  - `runPrivateGuest`（返回 `202`）：单活作业（忙时 `409`），`requestId` 须严格等于 `nextRequestId`（同号同参幂等去重，同号异参返回 `409 ERR_OHOS_LINUX_REQUEST_REUSED`）；`cwd` 固定 `/workspace`，批量 `stdin`/`stdout`/`stderr` 各保留 16 KiB 尾部，`graceMs` 固定 10s；环境不隐式继承宿主变量。
  - `setProxy`（返回 `202`）：仅本 Node 会话有效，支持 `inherit` / `direct` / `manual`（`httpProxy`/`httpsProxy`/`noProxy`）；`manual`/`direct` 禁止作业 `env` 再携代理别名（否则 `400 ERR_OHOS_LINUX_PROXY_ENV_CONFLICT`）。HTTP `localhost`/`127.0.0.1` 映射至 TinyEMU 宿主 `10.0.2.2`（拒绝其余 `127/8`、`::1` 及 HTTPS loopback）；`NO_PROXY` 自动合并 `localhost,127.0.0.1,::1,[::1],gitee.com,.gitee.com,huaweicloud.com,.huaweicloud.com`（保留整值 `*`）。
  - `discardRetained`（完成后返回 `200`）：保留实例损坏/代际不符时唯一恢复出路，需在关停且未持活 VM 时经 `.lock` 先改名 `.discard-*` 同步再递归删除；若本进程曾建 VM 则返回 `409 ERR_OHOS_LINUX_RESTART_REQUIRED`。
  - `shutdown`（返回 `202`）：不可逆最终屏障；App 在调用 `nativeStop` 前必须轮询 `GET` 至 `shutdownComplete: true && retirement.resourcesRetired: true`。
- **关键状态语义**：
  - `state`: `disabled | installing | enabled | disabling | stopping | stopped | unavailable | failed | unknown`。
  - `retirement.cleanCheckpoint`: 仅在 `guestClose`（`rootfsSync: true`）、`native.joined === true && retirementError === false` 与 `instance.json` 落盘均成功时为 `true`。
  - `nativeMemoryRelease`: 持有过原生 VM 后恒为 `'process-exit'`（`retirement.native.ramRetirement` 仅记录 join 后的页丢弃建议观测，不等于全进程内存释放）。
  - `job.diagnostic`: 非零退出（1–255、非取消/信号）基于完整 UTF-8 `stderr`（≤ 16 KiB）分类为 `dns | connection | tls-interrupted | tls-certificate | unknown`。

## 命令路由与 virtio-9p 工作区导出

- 转发命令（`gh`/`python3`/`python`/`pip`/`pip3`/`linux`）按语句缓冲，stdout+stderr 上限 64 MiB（超限 `ERR_OHOS_LINUX_OUTPUT_LIMIT`）；取消触发客体 PID namespace `SIGKILL`。`pip` 未预装时经 `ensurepip` 内置 wheel 引导，默认 `PIP_BREAK_SYSTEM_PACKAGES=1` 装入 `/workspace/.local`。
- 未开启返回 127（`ERR_OHOS_LINUX_DISABLED`），恢复中最多等 120s，作业通道忙最多等 10s（126 `ERR_OHOS_LINUX_BUSY`，与 `runPrivateGuest` 共用单通道）。
- 宿主侧经 `native/fs_export.c`（最多 4 个 9P 导出 `dsh0..dsh3`）以 `openat(O_NOFOLLOW)` / `fchmodat(AT_SYMLINK_NOFOLLOW)` 限制在导出根内；客体侧在独立 mount namespace 将导出子目录 bind 到与宿主一致的绝对路径（`read-only` 时 `remount,bind,ro`），作业以 UID 60081、`no_new_privs` 运行。
- `LinuxCommandBackend.dispose()` 封闭准入、解除外部 Writable 连接并排空输出，避免插件背压阻塞客体 EOF/ACK 收尾。

## 六件不可变资产构建与运行时打包

构建机通过 `tooling/ohos/build-linux-assets.py` 生成 6 个普通文件（严禁子目录/链接），由 `compose-runtime.py --linux-assets <dir>` 校验并纳入 `runtime/ohos/linux/assets/`（单文件压缩/展开均限 512 MiB，清单 ≤ 64 KiB）：

| 文件 | 角色 |
|---|---|
| `install-manifest.json` | 资产清单（含 Alpine 3.24.4 riscv64 华为源 URL/长度/SHA-256；归档本身不打进包） |
| `bbl64.bin` / `kernel-riscv64.bin` | RISC-V BIOS 与内核 |
| `tools.block` | 512 字节对齐的工具归档盘 |
| `bootstrap.ext4.gz` / `empty.ext4.gz` | 首次安装引导盘与空目标盘模板 |

```sh
# 1. 生成六件资产
python3 -I -B tooling/ohos/build-linux-assets.py \
  --diskimage /inputs/diskimage-linux-riscv-2018-09-23.tar.gz \
  --alpine /inputs/alpine-minirootfs-3.24.4-riscv64.tar.gz \
  --tools-root /inputs/approved-tools-root \
  --agent runtime/ohos/linux/guest-agent.py \
  --output /outputs/linux-images

# 2. 组装含 Linux 资产的运行时（有资产时必须配套 libdsh_linux.so）
python3 -I -B runtime/ohos/package/compose-runtime.py \
  --target ohos --dsh-prefix /outputs/prepared/dsh --process-prefix /outputs/prepared/process \
  --target-report /outputs/prepared/target-report.json --prepared-inputs /outputs/prepared/prepared-inputs.json \
  --regex-artifact /inputs/re2js-unicode.mjs --esbuild-prefix /inputs/esbuild-prefix \
  --linux-assets /outputs/linux-images/assets --imports-report /outputs/linux-imports.json \
  --node /tools/node --runtime-core app/ohos/entry/src/main/ets/runtime/RuntimeCore.ets \
  --out /outputs/runtime-with-linux
```

## 包的能力契约

基础 HAP、组件测试可使用 `--linux-mode optional`：允许不带 Linux，甚至只构建 native library 组件，此时检查结果为 `linuxAvailable: false`，不能宣称可运行 Linux 客体。如果 optional 输入实际包含完整资产与原生库，最终 HAP 也必须保留这项能力；Linux 完整包应在构建及发布前明确指定 `--linux-mode required`，缺少六件资产或原生库时退出非零，随后再检查实际 HAP（不能只依据构建机上的输入）。完整包的构建步骤：

- `build-hap.sh --linux-mode required` 使用前一步的 runtime ZIP 和包含已核验 `libdsh_linux.so` 的原生库目录。
- Linux runner 的 `check-arkts.sh --full ... --linux-mode required` 贯穿 SDK 前预检及最终 HAP 审计。使用 `tooling/ohos/ci/package-hap.sh` 时设置 `DSH_OHOS_LINUX_MODE=required`、`DSH_OHOS_LINUX_ASSETS=<六资产目录>` 并提供原生库。
- 正式发布前可以只读检查任何实物 HAP，不需要 SDK：`python3 -I -B runtime/ohos/package/linux-assets.py --hap /path/to/app.hap --linux-mode required`。这确认完整资产身份及库条目存在，不替代 ELF/ABI 审计、真实客体启动或设备测试。

公开的无伙伴包工作流使用预构建 native bootstrap，明确 optional，省略 Linux。仓库提供的私有发布仓工作流模板 `tooling/ohos/ci/harmony-hap.yml` 声明 required；维护者需要将它同步部署，并在 self-hosted runner 配好上述真实输入，否则构建应失败而非输出缺件的完整包。签名状态和 `--distribution` 只决定签名/权限，不代表包含 Linux；发布流水线必须自行明确其产物能力，不能凭 HAP 文件名推断。

## 验证入口

- 资产与组装：`python3 -I -B runtime/tests/ohos/linux-assets-package.test.py`
- 路由与清理：`node --test runtime/tests/ohos/linux-command-routing.test.mjs runtime/tests/ohos/linux-routed-disposal.test.mjs runtime/tests/ohos/linux-base-download.test.mjs`
- 9P 与挂载：`python3 tooling/ohos/tests/guest-mounts.test.py`、`python3 tooling/ohos/tests/linux-fs-export.test.py`
- 全量客体门禁：已登记于 `tooling/ohos/run-gates.py`（`linux-runtime-backend`、`linux-private-proxy`、`linux-clean-resume`、`linux-installation-owner`、`linux-command-routing-guest`、`linux-app-control-guest`）。
