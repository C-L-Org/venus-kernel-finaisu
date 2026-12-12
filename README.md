# venus-kernel-finaisu

> 小米 11（venus / SM8350）的 5.4 非 GKI 内核😋，内置了 [FinaSU](https://github.com/LyraVoid/FinaSU) 与 **SUSFS 2.4.0**。
>
> 一切改动都来自公开上游，肥鱼和鸡皮体参与了搭建、排错与文档撰写。
>
> ⚠️刷机风险自负，你应该知道你在做什么

**最新稳定版：`ak3-susfs-21`** —— FinaSU **v2.0.2** + **Inline 后端转正** + **SUSFS 路径隐藏修复（v04）** + 充电/稳定性修复（2026-12-12）

> 📝 **更新日志只有一个地方：[FixedInfo.md](FixedInfo.md)**（标题 / 时间 / 修复内容及改动 / 测试结果 / 影响范围）。
> README 只描述「现在是什么样」，每次改了什么、实测结论如何，一律写进 FixedInfo.md，不再往 README 里堆历史。

---

## 目标设备

| 项 | 值 |
|---|---|
| 机型 | Xiaomi 11（venus / M2011K2C） |
| SoC | Snapdragon 888 / SM8350 |
| 内核基线 | Linux 5.4.302（`C-L-Org/android_kernel_xiaomi_sm8350_miyume`） |
| 原厂内核 | `5.4.274-qgki-gcc3ec22f5061` |
| Android | 广泛兼容澎湃和类原生 |
| 工具链 | ZyCromerZ Clang 14.0.6 |
| 内核类型 | **非 GKI**，vendor 树 |
| Root | FinaSU **v2.0.2**（ak3-susfs-21 起默认 **Inline** 后端） |
| SUSFS | **v2.4.0**（上游 pin `ec03d0c`，SELinux native hooks） |

---

## 快速开始

1. 到 **[Releases](../../releases)** 下载最新稳定包（`ak3-susfs-*`）
2. 进 **TWRP** 刷入或者 APP 刷入
3. 重启，打开 FinaSU —— 首屏显示 **「工作中」** 即完成

**管理器版本要对上**：内核编入的是 FinaSU 的管理器签名与协议版本，管理器 APK 与内核不匹配时表现为「不识别 / 只读 / 不支持」。

---

## 核心

### 一、5.4 兼容层：头文件法（`-include`，不动内核源文件）

FinaSU 基线是 5.10+，vendor 5.4 树缺头文件与 API。做法是 `scripts/preflight.sh` 生成兼容头 + `scripts/ksu54-compat.h` 补齐定义，再往 `KernelSU/Kbuild` 追加一行：

```make
ccflags-y += -include $(srctree)/include/linux/ksu54_compat.h
```

所有翻译单元一次性命中，**内核源文件一行都不用改**，也不插 `ksu_handle_*` 调用点。

| 5.4 缺什么 | 处理 |
|---|---|
| `<linux/pgtable.h>`（5.8 拆出） | 生成壳 → `<asm/pgtable.h>`，补 `__p4d_to_phys` |
| `<linux/minmax.h>`（5.10 拆出） | 生成壳 → `<linux/kernel.h>` |
| `<linux/hex.h>`（6.2 拆出） | 生成壳 → `<linux/kernel.h>` |
| `*_user_nofault` 系列（5.8） | `pagefault_disable` + 原子拷贝手写实现 |
| `untagged_addr()`（5.7） | 恒等宏 |
| `TWA_*`（5.8） | `#define` 成 `true` / `false` |

`preflight.sh`（现行 v2）另外三件事：桩函数挪进 `extension/` 独立对象、preinit 从 Kbuild 摘对象并注册真实空实现、SUSFS 关闭时补签名精确匹配的 `ksu_handle_*` stub（`sys_reboot` 必须返回 `-EINVAL`）。

> `ksu54-compat.sh` / `ksu54-v121.sh` 是早期逐文件打补丁版本，仅作排查备用。

### 二、ksud 策略：默认内嵌匹配版本

Android 16 的 app seccomp 拦掉了 `syscall(SYS_reboot, ...)`，ksud 只能读 `/proc/self/fd` 里内核注入的 fd，而目标固定是 `/data/adb/ksud` —— **文件缺失 = 两条路全断**。

| 层 | 做法 |
|---|---|
| 内核侧 fallback | `scripts/ksu-su-fallback.sh`：ksud 缺失时改用 `/system/bin/sh` 直通，保证仍能拿到 root shell |
| AK3 打包 | `scripts/ak3-ksud.sh`：`embed_ksud=true`（默认）从 APK 抽 `libksud.so` 装到 `/data/adb/ksud` 并软链；`false` 则删除设备旧版，由管理器自己装 |

> `embed_ksud=false` 的副作用：首次开机没有 ksud，overlay 模块全失效，管理器装好后通常要**重启两次**才恢复（root 本身不受影响）。

### 三、SUSFS 2.4.0 集成

本树自带 SUSFS **v2.4.0**（pin `ec03d0c`），`scripts/susfs-setup.sh` 把它接进 FinaSU 与 5.4 内核，`scripts/susfs-version.sh` 保证内核如实汇报协议版本。

核心变化是 **SELinux hide 从驱动移进 `security/selinux`**（native hooks），涉及 `fs/susfs.c`、`services.c`、`hooks.c`、`selinuxfs.c`、`block/ioprio.c`、`kernel/sys.c`。

**踩过最深的一个坑（fastboot 级）**：2.4 的 SELinux 改动**不能改全局函数**（`string_to_context_struct` / `security_compute_av_user`），污染 init 早期 setcon 会直接进 fastboot。正确做法与上游一致：**新增独立函数，只被 susfs 自己的接口调用**。

FinaSU v1.8.2+ 的 Kbuild 会 grep `selinuxfs.c` / `hooks.c` 的五项特征，缺任一项 → 「安全 → 隐藏 SELinux 修改」灰掉。本树五项齐全。

### 四、SELinux 隐藏（5.7+ API 的 5.4 backport）

5.4 没有 `struct selinux_policy`（5.7 才引入），现在按探测器分层（type 存在性 → access 规则位 → status/sequence 自洽 → 重复性比对）做真正的 backport 拦截，而不是空 stub。

历史两步修：①上游 `selinux_hide` 在 `CONFIG_KSU_SUSFS=y` 下整块空转（`#ifdef CONFIG_KSU_SUSFS return 0`），改成 `#if 1` / `#if 0` 才装上 hook；②context oracle 改用**原生 type 白名单快照**（`apply_kernelsu_rules()` 开头、早于 KSU 注入），`setprocattr` 返回 `-EINVAL` 表示「不存在」。

### 五、功耗 / 调度 / 内存调优（构建时自动应用）

`venus_defconfig` 没设默认 governor，Kconfig 会兜底 `performance` —— 8 核恒满频。CI 默认即省电形态，无需勾选。

| 组件 | 文件 | 作用 |
|---|---|---|
| 默认 governor | `scripts/power-tune.sh` | 改 `schedutil`（含 verify） |
| PELT 修复 | `sched-patches/pelt-force.patch` | **必需**，`schedutil` + WALT util 信号会卡第一屏，强制 PELT 即正常 |
| 输入提升 | `sched-patches/s1-input-boost-off.patch` | `cpu-boost` 输入提升默认关，触摸不拉 min 频 |
| IO 推频 | `sched-patches/s2-io-is-busy-off.patch` | WALT `io_is_busy` 默认 0 |
| 频率抖动 | `sched-patches/s4-sugov-damping.patch`（**默认不应用**） | 降抖动有效但实测拖慢开机约 25s，ak3-susfs-14 起移出默认构建 |
| 内存回收 | `scripts/venus-tune.sh` | 打开 `LRU_GEN_ENABLED`（MGLRU 真正生效）。**只开这一项**，`INIT_ON_ALLOC_DEFAULT_ON` / `DEBUG_LIST` 保持原样，verify 里仅 warning |

补丁由 `sched-tune.sh` / `venus-tune.sh` 在 CI 克隆内核后应用，幂等 + `git apply --check` 门禁，内核树漂移时显式失败。

### 六、稳定性 backport（5 项）

来源 `hushangda/android_kernel_xiaomi_sm8350_venus@5d8a2f29`，`scripts/stability-tune.sh` 应用，补丁在 `scripts/stability-patches/`。

| 补丁 | 位置 | 修复 |
|---|---|---|
| s01 | `fs/f2fs/node.c` | NAT 树读锁缺失 + fsync 重试补 page mapping 检查 |
| s02 | `kernel/time/hrtimer.c` | 不往正在下线的 CPU timer base 上 arm，改 per-CPU CSD 远程重编程 |
| s03 | `kernel/sched/rt.c` | RT 可推送性 + self-IPI |
| s04 | `fs/erofs/zdata.c` | `in_atomic()` 改显式 rcu/preempt 判定 |
| s05 | `drivers/block/zram/zram_drv.c` | 写回尺寸加锁 |

> **风险声明**：来自第三方作者，未经上游合并验证。s02 属时钟子系统自定义实现，刷后卡开机优先怀疑它。

### 七、venus 专用 UCSI/PD 驱动移植

本树原版 `ucsi_glink.c` 是通用版，缺小米私有 PD 协商：`typec_mode` 只报 default current、`pd_verifed=0`、电流被压在 0.5 A。

移植 hushangda 同源 5.4.302 版本（`venus-patches/v01-ucsi-glink.patch`）：PMIC GLINK 状态机保护、`pr_cmd`/`dr_cmd` per-device、**小米私有 PR/DR 角色互换**（`UCSI_SET_PDR` / `UCSI_SET_UOR`，55W/PPS 前提）。配套 `ucsi.h`/`ucsi.c`/`Makefile`/`Kconfig` 与本树字节级一致。

> 即使 PD 协商成功，电池 >45 °C 或后台负载重仍会被 `thermal-level 15/16` 压到 0.4 A —— 那是热限流。

### 八、Inline 后端与 su 修复（ak3-susfs-21 转正）

Inline 直调后端用 `CONFIG_KSU_HOOK_SUSFS_INLINE=y`。历史上 Inline 下 `su -c id` 只回 `uid=2000(shell)`，**run111 / run113 已在 Termux 实测 `uid=0(root)`**。

核心是两件事：①`fs/exec.c` 里 umounted 早退只对非 `su` 候选生效，`su` 仍进 sucompat；②`fs/open.c`、`fs/stat.c` 不再 `copy_to_user` 原地改写应用传入的 `/system/bin/su`，改为内核侧 `kern_path()` 内部查询 —— 旧写法会让应用拿着被改写过的路径去 exec 普通 shell，于是「su 有输出、UID 不变」。

回滚包 `ak3-susfs-20`（Tracepoint）。细节见 [docs/inline-su-issue.md](docs/inline-su-issue.md)。

### 九、SUSFS 路径隐藏修复（v04，ak3-susfs-21 起）

`susfs_is_inode_sus_path()` 要求 `TIF_PROC_UMOUNTED`，而该 TIF 只由 `sus_mount` 设置，`mount_prefixes` 为空时**从未置位** → 路径隐藏对所有进程失效。

修复（对齐上游 v2.4 语义）：判据改为 `susfs_is_current_app_uid()`（`uid % 100000 >= 10000`），保留 per-inode uid 对比与独立 FUSE 分支。补丁 `venus-patches/v04-sus-path-no-tif.patch`。

> 验证：普通 app 访问 `/data/adb`、`/storage/emulated/0/Download/advanced` 返回 ENOENT；su / system_server（uid < 10000）不受影响。

---

## 构建

全部 workflow 都是 **`workflow_dispatch` 手动触发**，单次全量约 **28 分钟**。

| Workflow | 作用 |
|---|---|
| `build-susfs.yml` | **现行主线**：FinaSU + SUSFS 2.4 + preflight v2 + 功耗/调度/内存调优 + 内嵌匹配 ksud；带 `disable_preinit` / `disable_susfs` 诊断开关 |
| `build.yml` | 上一代主线（无 preflight v2 / 无版本对齐） |
| `pure.yml` | 无 root 纯净内核，排查与回退用 |
| `pack.yml` / `pack-pure.yml` | 不重编，对已有 run 的 artifact 重新打 AK3 包 |
| `fix.yml` / `fix-v121.yml` | 历史构建线，保留参考 |

主要脚本：`preflight.sh`（兼容层）、`ksu54-compat.h`、`susfs-setup.sh`、`susfs-version.sh`、`susfs-uname-proc.sh`、`power-tune.sh`、`sched-tune.sh`、`stability-tune.sh`、`venus-tune.sh`、`ak3-ksud.sh`、`ksu-su-fallback.sh`、`venus-selftest.sh`、`collect-logs.sh`。

> CI 里 `actions/checkout` 用 `path: ci`，所以脚本真实路径是 `ci/scripts/*`。

**构建门禁**：`ksu_handle_*`、`CONFIG_KSU`、`CONFIG_KSU_SUSFS_*`、`CONFIG_KPROBES` 这类符号**静默缺失**（`scripts/config` 不校验依赖，`olddefconfig` 直接丢弃且不报错）是踩过最深的坑。现在编译后逐项 grep `.config`，缺任一项 `::error::` + 打印依赖诊断 + `exit 1`，绝不放出「能刷但没有 root」的产物。

---

## 刷完自检

```sh
curl -sL -o /sdcard/Download/venus-selftest.sh \
  https://raw.githubusercontent.com/C-L-Org/venus-kernel-finaisu/main/scripts/venus-selftest.sh
su -c 'sh /sdcard/Download/venus-selftest.sh'
```

输出 `PASS / WARN / FAIL / SKIP` 汇总表，详细报告落在 `/sdcard/Download/venus-selftest-<时间>.txt`。给别人看日志用 `collect-logs.sh`。

---

## 踩坑速查

| 现象 | 原因 |
|---|---|
| 「安全 → 隐藏 SELinux 修改」灰掉 | `selinuxfs.c` 缺 `[SEL_ACCESS] = handle_sel_write_access` 等五项特征，Kbuild 检测不通过 |
| `adb shell su` 回 `uid=2000(shell)` | FinaSU 默认 `allow_shell=false` + `shell_su_adb_only`；CI 已 patch `allow_shell=true` 并对 uid 2000 放行 |
| 刷入后直接进 fastboot | 2.4 的 SELinux 改动改了全局函数，污染 init 早期 setcon 路径 |
| 卡一屏（开机 logo 卡死） | 早期挂载前缀过滤用 `GFP_KERNEL` + `d_path()` 在 `namespace_lock` 内睡眠死锁；现改 `GFP_ATOMIC` |
| 卡小米 logo（recovery 可进、非 panic） | `schedutil` 没配 `pelt-force`：WALT util 信号早期挂死 |
| 卡第一屏 / 黑屏重启 | hook 调用点是 v1.2.1 时代的，却拼了 master 实现（签名、符号名对不上） |
| FinaSU 报「获取 Root 失败」 | `/data/adb/ksud` 缺失 + Android 16 seccomp 拦 reboot syscall |
| 升级管理器后空载功耗升高（~2.6 W） | 设备旧版 ksud 与新版管理器不匹配，后台反复重试；默认内嵌匹配版本即覆盖 |
| 首次开机模块全失效、root 正常、重启两次才恢复 | 用了 `embed_ksud=false` |
| SUSFS 页只读 / `unknown_protocol` | 内核汇报版本串与管理器要求不一致 → `susfs-version.sh` 对齐 |
| 管理器不识别 / 全功能不可用 | 管理器 APK 与内核内嵌签名/版本不对应 |
| SUSFS「隐藏模块名称 / 隐藏挂载前缀」不可用 | 管理器写模式 open 探测 `/proc/susfs_hide_*`，节点权限必须 0666 |
| `cat /proc/susfs_hide_modules` 无限刷屏 | proc read 缺 `*ppos += ret`（已由 v02 补丁修复） |
| 普通 app 仍能看到 `/data/adb`、`/sdcard/TWRP` | `sus_path` 判据要求 `TIF_PROC_UMOUNTED`，未置位即失效（已由 v04 修复） |
| 春秋探测器报「zygote 有 selinuxfs 权限」 | 对 `/sys/fs/selinux/access` 的写没按原生语义返回 `EACCES` |
| 春秋报 `direct syscall and libc views disagree` | 对特权域也一律拒绝 → 只对非特权域拒绝 |
| 春秋报 `system_server execmem` / `zygote -> adb_data_file search` | type 层已拦住，探测器下探到 access 规则位 → `ksu54_mask_avd()` 掩码 |
| 探测器报 `adbd -> adbroot binder` | 来自当前 ROM 的 `system_ext_sepolicy.cil`，**不是本内核或 FinaSU 引入** |
| 改了 SELinux 代码行为没变、`dmesg \| grep ksu54` 全空 | `susfs-setup.sh` 中途退出，检查 CI 日志有没有 `=== [SUSFS] step4g` |
| `fatal error: 'linux/pgtable.h' file not found` | 5.8 才拆出的头文件，交给头文件法兜底 |
| `undefined symbol: ksu_handle_devpts` | vendor 树仍带旧 hook，FinaSU 已不实现 → 补签名匹配的 stub |
| `-DKSU_NO_PREINIT` 不生效 | 调用方自己 extern 声明仍产生外部引用 → 摘对象 + 真实空实现 |
| AK3 里 `chcon: not found` / `ls: invalid option -- Z` | osm0sis busybox 精简，已加守卫 |
| 编译出「无 root」的 Image | `CONFIG_KSU` 依赖被静默丢弃，已有硬门禁拦截 |

---

## 刷机风险提示

- 涉及 boot 分区，**刷前务必备份原厂 boot**
- 首次刷建议备好原厂 `boot.img` 或可进入的 TWRP
- 内核与 ROM 版本强相关，跨大版本 ROM 升级后可能需要重刷
- 卡第一屏时 panic 往往来不及写 pstore，TWRP 里读不到日志属正常，不是「没有线索」

---

## 目录结构

```
.github/workflows/     CI 定义
scripts/               构建、调优与 AK3 脚本
  sched-patches/       schedutil / cpu-boost / WALT 补丁
  stability-patches/   f2fs / hrtimer / rt / erofs / zram backport
  venus-patches/       venus 专用驱动移植与 SUSFS 修补
docs/                  专题分析（如 inline-su-issue.md）
FixedInfo.md           **更新日志（唯一）**
README.md              本文档
LICENSE                许可证
```

---

## 更新日志

**所有修复记录、测试结果、影响范围都写在 [FixedInfo.md](FixedInfo.md)**，按时间顺序追加，格式：

```
### 此次修复的标题
时间：YYYYMMDD
修复内容及改动：1.XXX
测试结果：在 XXX 条件下，XXX
影响范围：XXX
```

以后不再往 README 里加历史段落 —— 想知道某个版本改了什么，直接翻 FixedInfo.md。

---

## 贡献者

| 贡献者 | 贡献 |
|---|---|
| **@cvbyisme** | 项目发起、内核 fork 维护、构建与实机验证 |
| **@LuNanzhi**（仓库共创者） | preflight 兼容层思路、bugreport 定位、AK3 内置 ksud 路线、功耗调优方案与实机二分、SUSFS 2.4.0 全功能移植与排错 |
| 肥鱼和鸡皮体 | 代码实现、CI 调试、文档撰写 |

---

## 参考仓库

- [LyraVoid/FinaSU](https://github.com/LyraVoid/FinaSU) —— root 实现
- [simonpunk/susfs4ksu](https://gitlab.com/simonpunk/susfs4ksu) —— SUSFS 上游（v2.4.0 pin `ec03d0c`）
- [MiYume0721/android_kernel_xiaomi_sm8350_miyume](https://github.com/MiYume0721/android_kernel_xiaomi_sm8350_miyume) —— 内核基线
- [osm0sis/AnyKernel3](https://github.com/osm0sis/AnyKernel3) —— AK3
- [hushangda/android_kernel_xiaomi_sm8350_venus](https://github.com/hushangda/android_kernel_xiaomi_sm8350_venus) —— venus 同源内核：`ucsi_glink.c`、5 项稳定性 backport、6.18 移植均取自该仓库

---

## 注意（很重要）

- 从 **FinaSU 管理器** App 内刷写时，刷写器用 `magiskboot` 直接 patch boot 分区，**不执行 `update-binary`** —— AK3 脚本（含 ksud 清理）只在 **TWRP 和 KF** 下生效。
- 刷 boot 不会清掉 `/data/adb/ksud`，更新或删除 ksud 必须靠 AK3 脚本（TWRP 刷入）或手动命令。
- 默认**内嵌匹配版本 ksud**：刷入即覆盖旧版，不存在「无 ksud 空窗」，模块第一次开机即正常；`ksu-su-fallback` 仍作为兜底。
- 管理器版本要与内核内嵌签名/协议对应，旧版管理器会显示「不支持 / 未知协议」。

---

## License

见 [LICENSE](LICENSE)。
