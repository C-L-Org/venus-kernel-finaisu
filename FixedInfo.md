# 更新日志-修复方案-测试结果汇总

> 本文件是**唯一的更新日志场地**：以后每次修复 / 改动 / 实测结论都按下面的格式**加到最前面**（最新的在最上面，倒序），README 不再记录历史。
> 格式：
>
> ```
> ### 此次修复的标题
> 时间：XXXXYYZZ
> 修复内容及改动：1.XXXX
> 测试结果：在XXX条件下，XXXX
> 影响范围：XXXX
> ```

示例：
### 此次修复的标题
时间：XXXXYYZZ
修复内容及改动：1.XXXX
测试结果：在XXX条件下，XXXX
影响范围：XXXX

---

### 仓库治理：分支清理 + FixedInfo.md 定为唯一更新日志
时间：20261212
修复内容及改动：1. 内核仓 `android_kernel_xiaomi_sm8350_miyume` 删除 4 个已被 main 完全包含的分支（`fix/inline-su-swap`、`inline-hooks`、`sync/upstream-run62-20261204`、`tracepoint`）；2. 构建仓 `venus-kernel-finaisu` 删除 7 个过期实验分支（`archive/backlight-experiments-20261128`、`build/finasu-latest-run62-20261204`、`build/run62-upstream-20261204`、`test/run62-nos4`、`test/selinux-hide-stock-susfs23-20261204`、`feat/finasu-1.5.0`、`docs/readme-refresh`）与 `upgrade/finasu-v2.0.2`（改动已备份成 2 个 patch）；3. README 精简重写（416 → 285 行，只描述现状），历史段落迁到本文件；4. 明确本文件为唯一更新日志场地，新条目加到最前面。
测试结果：删除前均核对了合并状态（`git rev-list --count origin/main..origin/<branch>` + `merge-base --is-ancestor`）或已有替代提交；未影响任何构建与 release 引用（无 tag 指向被删分支）。
影响范围：仅仓库结构；`master` 暂留，待 MGLRU 进 main 并构建验证后删除。

### 内存回收调优重启：只开 LRU_GEN_ENABLED（PR#9）
时间：20261212
修复内容及改动：`master` 弃用后，其 B 档配置在 main 从未落地（内核现状是 `CONFIG_LRU_GEN=y` 但 `LRU_GEN_ENABLED` 未设，MGLRU 实际没生效）。按最保守口径并回 `scripts/venus-tune.sh`：`apply` 模式用内核自带 `scripts/config` 对 `arch/arm64/configs/venus_defconfig` 执行 `--enable LRU_GEN --enable LRU_GEN_ENABLED`；`verify` 模式把 `LRU_GEN_ENABLED=y` 作为硬门禁。**明确不动** `INIT_ON_ALLOC_DEFAULT_ON` 与 `DEBUG_LIST`（分别对应分配清零硬化与链表调试检查，属性能换安全，缺实测数据），verify 里只打印 `::warning`。
测试结果：`bash -n` 通过；PR#9 合入 main（`7aa67dc`）后触发测试构建（run 48938189486，`kernel_ref=main`、`ksu_ref=v2.0.2`）验证 `out/.config` 中 `CONFIG_LRU_GEN_ENABLED=y` 与 gate 输出；实机效果待刷入观察待机功耗 / 后台保活 / dmesg vmscan。
影响范围：仅此后构建的包，已刷 Boot 不受影响；5.4 树的 MGLRU 属 backport，成熟度低于上游 6.1，vendor 侧内存回收路径存在假设差异风险。

### 自动亮度瞬降：内核侧背光防抖补丁（PR#1，run114 验证）
时间：20261212
修复内容及改动：在 `techpack/display/msm/sde/sde_connector.c` 增加背光写入阻尼（+29/−0）：40% 阈值 + 1500 ms 时间窗内的瞬降请求被抑制。为不把 Inline 实验带进主线，未直接合 `brightness-observe-run113`（领先 main 9 个 commit），而是基于 main `788ccf66` 新建 `fix/bl-damp-transient-dips`，只取这一条 commit（`4ffa59ef`）开 PR#1，squash 合入 main（`c1957e48`）。
测试结果：run114（`venus-FinaSU-20261212-run114.zip`）用户目测亮度瞬降已生效，作为该修复的验证基线包；长周期误伤观察（快速连续调暗、极暗环境首次降到很低）仍在进行。
影响范围：仅背光调光路径；阈值 40% / 1500 ms 为当前生效参数，若确认误伤再调整。README 暂未写入该修复说明，等长周期验证后再补。

### SUSFS 路径隐藏对普通 app 失效（v04：不再依赖 TIF_PROC_UMOUNTED）
时间：20261212
修复内容及改动：`susfs_is_inode_sus_path()` 原本要求 `susfs_is_current_proc_umounted_app()`（`TIF_PROC_UMOUNTED` + uid>=10000），而该 TIF 只由 `sus_mount` 设置，`mount_prefixes` 为空时从未置位，导致路径隐藏对所有进程失效。改为对齐上游 v2.4 语义：判据用 `susfs_is_current_app_uid()`（`uid % 100000 >= 10000`），保留 per-inode uid 对比与独立 FUSE 分支。补丁 `venus-patches/v04-sus-path-no-tif.patch`。
测试结果：普通 app 视角（MT 管理器关闭 root 模式）访问 `/data/adb`、`/storage/emulated/0/Download/advanced` 均返回 ENOENT；su / system_server（uid < 10000）不受影响。
影响范围：仅被标记的 4 个路径；开机关键进程（uid 0/1000/1013）不在影响范围，风险低。

### Inline 后端 su 失效（UID 2000）：sucompat 提前 + 不再改写调用者路径
时间：20261212
修复内容及改动：1. `fs/exec.c`（`do_execveat_common`）里 Inline 下 `susfs_is_current_proc_umounted()` 的早退只对非 `su` 候选生效，`su` 仍进入 `ksu_handle_execveat()`，是否放行交给 sucompat 自己的授权检查；2. `fs/open.c`（`do_faccessat`）与 `fs/stat.c`（`vfs_statx`）不再 `copy_to_user` 原地把 `/system/bin/su` 改写成 `/system/bin/sh`，改为内核侧 `kern_path("/system/bin/sh")` 内部查询；3. `venus_defconfig` 切到 `CONFIG_KSU_HOOK_SUSFS_INLINE=y`（ak3-susfs-21 起 Inline 为默认后端）。
测试结果：run111 与 run113 在 Termux 实测 `su` → `uid=0(root)`、SELinux context `u:r:ksu:s0`；普通 app 未授权仍拿不到 root。旧写法「su 有输出但 UID 不变」的成因已确证是应用拿被改写过的路径去 exec 了普通 shell。
影响范围：Inline 后端构建（`kernel_ref=inline-exp-su-uid2000` 及默认线）；回滚包 `ak3-susfs-20`（Tracepoint）。授权范围与 SUSFS 隐藏逻辑均未放宽。

### AK3 移除「向 Download 复制 ksud」兜底
时间：20261206
修复内容及改动：删除 `scripts/ak3-ksud.sh` 中「找出 `/sdcard`、`/storage/emulated/0` 等 Download 目录并无条件复制 ksud / 生成 `ksud-install.sh`」的兜底块，保留 `/data/adb/ksud` 正常安装与未内置 ksud 时清理旧版本逻辑。
测试结果：改动推送后触发测试构建 run95，未再向共享存储写文件。
影响范围：仅 AK3 打包脚本；安装失败时不再往设备 Download 目录落文件（避免触碰用户共享存储）。

### 挂载 PR#10（dynamic_fps SELinux 放行）测试包 run73
时间：20261205
修复内容及改动：从内核仓基线 `84d6bdb` 新建 `test/venus-pr10-dynamic-fps`，以单文件 `security/selinux/ss/services.c` 形式打上上游 PR#10（`git apply --check` 干净通过），由 `build-susfs.yml` 构建，不动主线分支。
测试结果：构建成功，发布 `venus-test-73`（约 29 MB）；真机自动亮度复测初步通过。后续发现 `sscrpcd` 读 `dynamic_fps` 仍被 SELinux 拒绝，PR#10 未覆盖该运行路径。
影响范围：仅测试分支产物，主线未合入。

### FinaSU latest 版本解析 + AK3 ksud 版本绑定（run70 / run71）
时间：20261204
修复内容及改动：1. run70 合并 MiYume 上游并沿用 run62 workflow 形态；2. 新增 `scripts/resolve-finasu.py`，把 `ksu_ref=latest` 或版本 tag 解析成同一个稳定 Release，内核源码 tag、管理器 APK、ksud 三者绑定，APK 走 GitHub asset SHA256 校验，ARM64 ELF 检查失败即构建失败；3. AK3 写出 `finasu-release.txt` 与 `ksud.sha256`，修掉「AK3 打包脚本硬编码管理器 APK v1.7.0 且缺版本绑定」的老问题。
测试结果：run70 真机首次开机检查通过；run71 刷入后管理器 ksud 1.8.2 匹配、SUSFS 已应用；改动已合入内核与 CI 主线。
影响范围：CI 构建输入解析与 AK3 打包；默认 `ksu_ref=latest`。

### 稳定性 backport 5 项（f2fs / hrtimer / rt / erofs / zram）+ s4 移出默认
时间：20261201
修复内容及改动：1. 从 `hushangda/android_kernel_xiaomi_sm8350_venus@5d8a2f29` 取 5 个补丁（`s01` f2fs NAT 读锁 + fsync 重试检查、`s02` hrtimer 不往下线 CPU 上 arm 改 per-CPU CSD、`s03` RT 可推送性 + self-IPI、`s04` erofs `in_atomic()` 改显式判定、`s05` zram 写回尺寸加锁），由 `scripts/stability-tune.sh` 幂等应用并 `git apply --check` 门禁；2. `s4-sugov-damping`（schedutil 限速补偿）实测拖慢开机约 25s，从默认构建移除。
测试结果：`s01` 对应的 `node_write` 缺锁在 `tracepoint` 树上代码级确认存在；整体未见新的卡开机回归，但夜间重启现象未被证实解决。
影响范围：/data（f2fs）、suspend、RT 调度、erofs、zram 写回路径；`s02` 属时钟子系统自定义实现，卡开机时优先怀疑。

### 功耗调优：默认 schedutil + 强制 PELT（并向上游提 PR#8）
时间：20261130
修复内容及改动：1. `scripts/power-tune.sh` 把默认 governor 从 `performance` 改为 `schedutil`（含 verify 模式）；2. 新增 `sched-patches/pelt-force.patch`，让 schedutil 走内核原生 PELT util 信号（WALT 调度器本身保留）；3. 向上游 MiYume 提 PR#8（schedutil/WALT 功耗调优），后因可能带来启动回归主动关闭、避免污染上游。
测试结果：二分结论——`performance` 正常、`conservative` 正常、`schedutil` 纯改 + 禁 fast_switch **卡小米 logo**、`schedutil` + 强制 PELT 正常。
影响范围：所有构建线默认省电形态；调度频率响应变化，任务放置/boost 逻辑不变。

### 自动亮度瞬降排查与 venus-abfix 用户态修复模块
时间：20261128
修复内容及改动：1. 交付 run67 诊断内核（含背光写入观测）区分内核侧与用户态成因；2. 确认瞬降由 `vendor.sensor-notifier` 相关路径触发后，制作 KernelSU 模块 `venus-abfix` v1.0（停用并持续阻止 `vendor.sensor-notifier` 运行）；3. 背光内核实验分支归档，`main` 回退到实验前状态。
测试结果：模块可稳定压制瞬降；内核侧背光实验未证明是根因，故未合入。
影响范围：仅设备侧模块，不改内核；观测日志保留在 `#output` 供后续分析。

### ksud 策略：默认内嵌匹配版本，首次开机不再「无 ksud 空窗」
时间：20261108
修复内容及改动：1. 内核侧 `scripts/ksu-su-fallback.sh` 接上 FinaSU 里早已定义但从未使用的 `SH_PATH` 死代码，ksud 缺失时直通 `/system/bin/sh`；2. `scripts/ak3-ksud.sh` 在 AK3 打包时统一处理：`embed_ksud=true`（默认）从 APK 抽 `lib/arm64-v8a/libksud.so` 装到 `/data/adb/ksud` 并软链 `/data/adb/ksu/bin/ksud`，`false` 则删除设备旧版。
测试结果：2026-11-02 TWRP 实机确认 `/data/adb/ksud` 存在（7,717,840 B，md5 `2c5fc89e…`，SELinux `u:object_r:ksu_file:s0`），重启后管理器显示「工作中」。`embed_ksud=false` 实测（2026-11-08）首次开机模块全失效，管理器装好 ksud 后需重启两次恢复。
影响范围：所有 AK3 产物；`embed_ksud=false` 属可选形态。

### perf：启用 MGLRU（LRU_GEN_ENABLED），关闭 init_on_alloc / DEBUG_LIST
时间：20261107
修复内容及改动：在 `.github/workflows/build-susfs.yml` 追加 B 档配置：`--enable LRU_GEN --enable LRU_GEN_ENABLED --disable INIT_ON_ALLOC_DEFAULT_ON --disable DEBUG_LIST`，并加 `CONFIG_LRU_GEN_ENABLED=y` 的 config gate。同日 11:55 有一次 revert（`b2dcabb`），实际只是删除 `scripts/power-tune.sh` 里与 workflow 重复的那一份，该 revert 未进入 main 历史。
测试结果：当时无独立实机 A/B 结论，配置仅存在于已弃用的 `master` 分支快照。
影响范围：内存回收路径（MGLRU）、分配清零硬化、链表调试检查。后续见 2026-12-12 的最保守重启条目。

### FinaSU selinux_hide 在 5.4 上空转 + context oracle 改用原生 type 白名单
时间：20261106
修复内容及改动：1. 上游 `ksu_selinux_hide_enable()` 开头 `#ifdef CONFIG_KSU_SUSFS return 0`，`CONFIG_KSU_SUSFS=y` 构建下 4 个 hook 一个都没装 → 改成 `#if 1` / `#if 0`（注意必须带空格，`#if1` 会报 invalid preprocessing directive），落在 `scripts/susfs-setup.sh` step4e；2. context oracle 改为在 `apply_kernelsu_rules()` 开头（早于 KSU 注入）快照 `policydb.p_types` 全部原生 type 名，foreign 判定走白名单，snapshot 失败 fail-safe 退回关键词表；3. 修 `ksu54_parse_type_component` 取错段（原取 role，应取 `u:role:type` 第 3 段）与 snapshot 重试污染问题（`ksu54_snapshot_tried` 只尝试一次）。
测试结果：刷后 `dmesg | grep ksu54` 显示 `snapshot N native SELinux types`（N>1000 正常）；`su 10123 -c 'exec 3<>/sys/fs/selinux/context; printf u:object_r:ksu_file:s0 >&3'` 返回 EINVAL。
影响范围：只对 uid>=10000 生效；su / system_server 等特权域行为不变。

### SUSFS「未知协议」：版本字符串对齐 + ctime 伪装位移笔误（PR#3）
时间：20261104
修复内容及改动：1. `include/linux/susfs.h` 的 `SUSFS_VERSION` 由 `v2.1.0` 改为 `v2.3.0`（逐项核对 23 个 `CMD_SUSFS_*` 命令编号与 `st_susfs_*` 结构布局，wire 协议完全兼容，差异仅内核内部实现）；2. 顺手修 `KSTAT_SPOOF_CTIME_TV_SEC` 笔误 `(1 < 8)` → `(1 << 8)`，否则 ctime 秒级伪装永不生效；3. workflow 在 `susfs-setup` 后加 step 运行 `scripts/susfs-version.sh`（幂等）。
测试结果：FinaSU v1.4.2 管理器不再显示「未知协议」，SUSFS 页只读解除；产出 `ak3-susfs-1` / `venus-FinaSU-20261104-run11.zip`（30,008,022 B，含 ksud）。
影响范围：仅改动版本字符串与一处位移笔误，不动 SUSFS 逻辑；管理器侧表现为功能从「不可用」变「可用」。