# venus-kernel-finaisu

> 小米 11（venus / SM8350）的 5.4 非 GKI 内核😋，内置了 [FinaSU](https://github.com/LyraVoid/FinaSU) 与 **SUSFS 2.4.0**。
>
>
> 一切改动都来自公开上游，肥鱼和鸡皮体参与了搭建、排错与文档撰写。
>
> ⚠️刷机风险自负，你应该知道你在做什么

**最新稳定版：`ak3-susfs-21`** —— FinaSU **v2.0.2** + **Inline 后端转正** + **SUSFS 路径隐藏修复（v04）** + 充电/稳定性修复（2026-12-12）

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
| Root | FinaSU **v1.8.2**（Tracepoint 后端） |
| SUSFS | **v2.4.0**（上游 pin `ec03d0c`，SELinux native hooks） |

---

## 快速开始

1. 到 **[Releases](../../releases)** 下载最新稳定包（`ak3-susfs-*`）
2. 进 **TWRP** 刷入或者 APP 刷入
3. 重启，打开 FinaSU —— 首屏显示 **「工作中」** 即完成

**管理器版本要对上**：内核编入的是 FinaSU 的管理器签名与协议版本（v1.8.3 + SUSFS v2.4.0 协议），管理器 APK 与内核不匹配时会表现为「不识别 / 只读 / 不支持」。

---

## 核心

### 一、头文件法：用 `-include` 造 5.4 兼容层

**问题**：FinaSU 基线是 5.10+，vendor 5.4 树缺三个头文件、缺 `*_from_user_nofault` 系列、`TWA_*` 枚举也不存在。

**做法**：`scripts/preflight.sh` 生成兼容头 + `scripts/ksu54-compat.h` 补齐定义：

| 缺失项 | 来自版本 | 处理方式 |
|---|---|---|
| `<linux/pgtable.h>` | 5.8 拆出 | 生成壳 → `<asm/pgtable.h>`，补 `__p4d_to_phys` |
| `<linux/minmax.h>` | 5.10 拆出 | 生成壳 → `<linux/kernel.h>`，补 `min_t` / `max_t` |
| `<linux/hex.h>` | 6.2 拆出 | 生成壳 → `<linux/kernel.h>` |
| `{strncpy,copy_from,copy_to}_user_nofault` | 5.8 | `pagefault_disable` + 原子拷贝，手写实现 |
| `untagged_addr()` | 5.7 | 恒等宏（arm64 5.4 不做 tag 扩展） |
| `TWA_RESUME` / `TWA_NONE` / `TWA_SIGNAL` | 5.8 | `#define` 成 `true` / `false` |

**关键**：不逐个文件 `sed` 改 include，而是往 FinaSU 的 `KernelSU/Kbuild` 末尾追加一行 ——

```make
ccflags-y += -include $(srctree)/include/linux/ksu54_compat.h
```

所有翻译单元一次性命中，**内核源文件一行都不用改**，也不插入任何 `ksu_handle_*` 调用点。

`preflight.sh`（现行 v2）另外处理三件事：

- **devpts / vfs_fstat 等桩函数**从 `feature/sucompat.c` 挪到 `extension/` 独立对象，避免与 SUSFS 关闭时的链接缺符号互斥
- **preinit 关闭不能只靠 `-DKSU_NO_PREINIT`**（调用方自己 extern 声明会继续产生外部引用）→ 改从 Kbuild 摘掉 `preinit/*.o` 并注册真实空实现 `.c`
- **SUSFS 关闭时**补一份签名与 vendor 树 extern 完全匹配的 `ksu_handle_*` stub（`sys_reboot` 必须返回 `-EINVAL` 让真 reboot 流程继续）

> `scripts/ksu54-compat.sh` / `ksu54-v121.sh` 是早期「逐文件打补丁」版本，现在只作排查与备用；主线已切到 `preflight.sh`。

### 二、ksud 策略：默认内嵌匹配版本

**为什么必须处理**：Android 16 的 app seccomp 拦掉了 `syscall(SYS_reboot, ...)` 这条路，ksud 只能先扫 `/proc/self/fd` 拿内核注入的 fd；而内核 sucompat 注入 fd 时重定向的目标固定是 `/data/adb/ksud`。**文件缺失 = 两条路全断**，FinaSU 只会显示「获取 Root 失败」。

**当前策略**（`embed_ksud` 默认 `true`）：

1. **内核侧 fallback**（`scripts/ksu-su-fallback.sh`）：ksud 缺失时改用 `SH_PATH=/system/bin/sh` 直通，保证没有 ksud 时也能拿到 root shell。该宏在 FinaSU 源码里早已定义但从未被使用（死代码），这里接上。
2. **AK3 统一处理**（`scripts/ak3-ksud.sh`，CI 打包时**无论 `embed_ksud` 真假都会 append** 到 `anykernel.sh` 末尾）：
   - `embed_ksud=true`（默认）：从 FinaSU APK 抽 `lib/arm64-v8a/libksud.so`，装到 `/data/adb/ksud`（覆盖设备旧版）+ `/data/adb/ksu/bin/ksud` 软链；失败落到 `/sdcard/Download/ksud` 并生成 `ksud-install.sh`
   - `embed_ksud=false`（可选）：**删除设备上残留的 `/data/adb/ksud` 与 `/data/adb/ksu/bin/ksud`**，由管理器首次启动安装匹配版本
>
> **不内嵌（`embed_ksud=false`）的副作用**：首次开机没有 ksud，模块（overlay 挂载依赖 ksud 的 post-fs-data）会全部失效，管理器装好 ksud 后通常要**重启两次**才恢复正常（root 不受影响，走内核 su fallback）。实测 2026-11-08。仅在没有 ksud 的极致形态或排查时才用。

**已验证**（2026-11-02，TWRP 实机）：

```
- /data/adb/ksud installed
- reboot, then open FinaSU (root ready)
```

落地校验：`/data/adb/ksud` 7717840 B，md5 `2c5fc89e…`，SELinux 上下文 `u:object_r:ksu_file:s0`（由 ksud 运行时自动重设）。

### 三、SUSFS 集成与协议对齐（v2.4.0）

本树**自带** SUSFS **v2.4.0**（上游 [susfs4ksu](https://gitlab.com/simonpunk/susfs4ksu) pin `ec03d0c`，2026-11-09，分支 `gki-android15-6.6`），`scripts/susfs-setup.sh` 负责把它接进 FinaSU 与 5.4 内核；`scripts/susfs-version.sh` 保证内核如实汇报 **v2.4.0** 协议。

> 历史现象：早期版本 SUSFS 一直报「未知协议」，dmesg 里 `show_version` / `show_variant` / `get_enabled_features` 均 `ret:0`（内核能响应 ioctl），最终定位为版本字符串不一致 —— 已由 `susfs-version.sh` 彻底解决，不是集成方式问题。
>
> v2.4.0 pin 与上游 master 的差异：master（12-05，`58c8f258`）已包含 v2.5 早期改动（`sus_path_uid_filter` 等），与 FinaSU v1.8.2 管理器协议不对应，故**锁定 `ec03d0c`**。

### 四、SUSFS 2.4 全功能移植（ak3-susfs-16）

SUSFS 2.4 的核心变化是 **SELinux hide 从驱动移入 `security/selinux`**（native hooks），这是 5.4 移植工作量最大的部分：

| 文件 | 改动 |
|---|---|
| `fs/susfs.c` | 升级到 v2.4.0 pin：`sus_type` 注册、`avd_allowed` 伪装、`PRIORITY_UID_FILTER`、sus_path / sus_kstat / open_redirect / sus_map 全功能；5.4 适配（fsnotify `handle_event` 分支、`susfs_get_data_path` 兼容 readdir） |
| `security/selinux/ss/services.c` | **新增独立函数**：`susfs_string_to_context_struct()`、`susfs_security_context_to_sid_core()`、`susfs_security_compute_av_user()`；**原 `string_to_context_struct` / `security_compute_av_user` 零改动** |
| `security/selinux/hooks.c` | `setprocattr` 劫持（`handle_selinux_setprocattr`）；5.4 适配：`avc_has_perm` / `security_bounded_transition` 补 `&selinux_state` |
| `security/selinux/selinuxfs.c` | `context` 与 **`access`** 双劫持（`handle_sel_write_context` + `handle_sel_write_access`）；5.4 适配：`security_context_to_sid_force` 补 `&selinux_state` |
| `block/ioprio.c` / `kernel/sys.c` | PRIORITY_UID_FILTER 调用点 |

**踩过的坑（fastboot 级）**：2.4 的 SELinux 改动**不能直接改全局函数**——早期版本直接给 `string_to_context_struct` 加 sus_type 检查、给 `security_compute_av_user` 加 avd spoof，污染了 init 早期 setcon/policy 加载与全局权限检查路径，**直接进 fastboot**。正确做法是与上游一致：**新增独立函数，只被 susfs 自己的接口调用**。

**FinaSU v1.8.2 的 Kbuild 检测**（决定「隐藏 SELinux 修改」是否可用）：

```makefile
SUSFS_SELINUX_HOOKS := $(shell \
  grep -Eq '^[[:space:]]*\[SEL_CONTEXT\][[:space:]]*=[[:space:]]*handle_sel_write_context,' selinuxfs.c && \
  grep -Eq '^[[:space:]]*\[SEL_ACCESS\][[:space:]]*=[[:space:]]*handle_sel_write_access,'  selinuxfs.c && \
  grep -q 'ksu_selinux_hide_running' selinuxfs.c && \
  grep -q 'ksu_selinux_hide_running' hooks.c && \
  grep -Eq 'LSM_HOOK_INIT\(setprocattr,[[:space:]]*handle_selinux_setprocattr\)' hooks.c && echo y)
```

缺任何一项 → `KSU_SUSFS_HAS_SELINUX_HOOKS` 不定义 → **管理器「安全 → 隐藏 SELinux 修改」灰掉**。本树五项齐全。

**管理器显示对齐（proc 节点）**：FinaSU v1.8.2 的管理器通过 `open("/proc/<node>", write)` 探测能力，因此内核额外提供：

| 节点 | 作用 |
|---|---|
| `/proc/susfs_avc_spoof` | 读写 AVC log spoofing 状态（`echo 1/0` 开关） |
| `/proc/susfs_hide_modules` | 写模块名列表（每行一个，最多 16 个），`/proc/modules` 显示过滤**真实生效** |
| `/proc/susfs_hide_mounts` | 写挂载前缀列表（每行一个，最多 16 个），`/proc/mounts` + `/proc/self/mountinfo` 显示过滤**真实生效**（GFP_ATOMIC 安全版） |

> 节点权限必须为 **0666**：管理器用写模式 open 探测，0444 会被判为「不可用」。

**adb shell su**：FinaSU v1.8.2 release 默认 `allow_shell=false`，且新增 `shell_su_adb_only` / `is_adbd` sid 检查，导致 `adb shell su` 返回 `uid=2000(shell)`。CI 构建时自动 patch：

- `kernel/core/init.c`：`allow_shell = false` → `true`
- `kernel/supercall/perm.c`：`allowed_for_su()` 对 uid 2000 直接放行

> 注意：FinaSU v1.8.1（run71 时代）没有这些检查，所以旧版 adb shell su 正常；这是 v1.8.2 的行为变化，不是 SUSFS 2.4 引入的。

**实现说明（proc 节点与过滤）**：

- **隐藏挂载前缀**：真实生效。`fs/proc_namespace.c` 的 `susfs_show_vfsmnt()` / `susfs_show_mountinfo()` 里用 `GFP_ATOMIC` 拿页 + `d_path()` 只读遍历做前缀匹配，然后 `return 0` 跳过该挂载。`show` 回调运行在 `namespace_lock` 内**不能睡眠**——早期用 `GFP_KERNEL` 版本会死锁卡一屏，已改为 `GFP_ATOMIC`（`d_path` 只拿 rename_lock 读序，不与 namespace_lock 反向嵌套）。
- **隐藏模块名称**：真实生效。`kernel/module.c` 的 `m_show()` 里按列表过滤，`/proc/modules` 不再显示匹配的模块（builtin 内核对第三方 LKM 模块才有实际意义）。
- **AVC 伪装**：proc 节点可读写（`echo 1/0 > /proc/susfs_avc_spoof`），管理器显示可用。

### 五、SELinux 隐藏（5.7+ API 的 5.4 backport，双层拦截）

5.4 没有 `struct selinux_policy`（5.7 才引入），早期的兼容层直接把 `selinux_hide` 整块 stub 成空实现，等于该功能不存在。现在改为**真正的 backport**，并且行为语义按探测器文档对齐：

探测器不是单点检查，而是**分层的**：`type 名存在性` → `access 规则位` → `status/sequence 自洽` → `重复性 / syscall-libc 交叉比对`。所以这里按层拦截。

v2.4.0 起 SELinux hide 的 native hooks 走 `security/selinux/{services,hooks,selinuxfs}.c`（见上一节），FinaSU 侧只保留 `selinux_hide` 运行时状态管理。


### 六、功耗调优（已启用，实机验证）

**原因**：`venus_defconfig` 未设置默认 governor，Kconfig 会兜底成 `performance` —— 8 核恒满频，日常功耗/发热偏高。

**排查记录**：直接设默认 `schedutil` 会卡第一屏（小米 logo，recovery 可进，非 panic）。逐项二分：

| 组合 | 结果 |
|---|---|
| `performance` 默认 | 正常（满频） |
| `conservative` 默认 | 正常 |
| `schedutil` 默认（纯 / 禁 fast_switch） | **卡 logo** |
| `schedutil` 默认 + 强制 PELT 信号 | **正常** |

→ 根因：schedutil 的 **WALT util 信号路径**在早期启动时序下挂死；改用内核原生 **PELT** 信号即可。WALT 调度器本身保留（任务放置 / boost 不变）。

**正式方案**（构建时自动应用）：

| 组件 | 文件 | 作用 |
|---|---|---|
| 默认 governor | `scripts/power-tune.sh` | 构建时把默认 governor 从 `performance` 改为 `schedutil` |
| PELT 修复 | `scripts/sched-patches/pelt-force.patch` | schedutil 强制 PELT util 路径（**必需**，否则卡 logo） |
| 输入提升 | `scripts/sched-patches/s1-input-boost-off.patch` | `cpu-boost` 输入提升主开关默认关：触摸不再拉高 min 频；运行时 `echo 1 > /sys/devices/system/cpu/cpu_boost/input_boost` 可恢复 |
| IO 推频 | `scripts/sched-patches/s2-io-is-busy-off.patch` | WALT `io_is_busy` 默认 0：IO 等待不再推高频 |
| 频率抖动 | `scripts/sched-patches/s4-sugov-damping.patch`（**默认不再应用**） | QTI `transition_latency=0` 导致 schedutil 限速全为 0，且 `/vendor/bin/init.qcom.post_boot.sh` 每次开机把 `up/down_rate_limit_us` 写回 0。补丁曾在 `sugov_up_down_rate_limit()` 里强制 up 2ms / down 50ms + 三簇上限 1.6/1.9/2.0GHz，**降抖动有效但实测拖慢开机约 25s**，故 ak3-susfs-14 起从默认构建移除 |

补丁由 `scripts/sched-tune.sh` 在 CI 克隆内核后应用，带幂等与 `git apply --check` 门禁；内核树漂移时显式失败，不静默跳过。三条构建线（`build-susfs.yml` / `build.yml` / `pure.yml`）均已接入，**workflow 默认即省电形态**，无需额外勾选。


### 七、稳定性 backport（5 项，ak3-susfs-14 起）

来源 `hushangda/android_kernel_xiaomi_sm8350_venus@5d8a2f29`，由 `scripts/stability-tune.sh` 在 CI 克隆内核后应用（幂等 + `git apply --check` 门禁），补丁在 `scripts/stability-patches/`。

| 补丁 | 文件 | 修复内容 | 与现场现象的对应 |
|---|---|---|---|
| s01 | `fs/f2fs/node.c` | `f2fs_need_inode_block_update()` 读 NAT 树补 `node_write` 读锁；fsync 重试补 page mapping 检查 | 用户态整体冻结、IO 不动、无 panic |
| s02 | `kernel/time/hrtimer.c` | 不往正在下线的 CPU 的 timer base 上 arm，改用 per-CPU CSD 远程重编程 | `PM: suspend entry (s2idle)` 之后不回 |
| s03 | `kernel/sched/rt.c` | RT 任务可推送性 + self-IPI | — |
| s04 | `fs/erofs/zdata.c` | `in_atomic()` 换成显式 rcu/preempt 判定（本树无 PCPU_KTHREAD 分支，已适配） | — |
| s05 | `drivers/block/zram/zram_drv.c` | 写回尺寸加锁 | 内存压力下的回收路径 |

> **风险声明**：这批补丁来自第三方作者，未经上游合并验证。s02 属时钟子系统且为自定义实现，若刷后卡开机应优先怀疑它。回滚包：`ak3-susfs-11`（run62 形态）。
>
> **已验证的缺陷**：s01 对应的 `node_write` 缺锁在 `tracepoint` 树上**代码级确认存在**（`f2fs_need_inode_block_update()` 只持 `nat_tree_lock`）。

### 九、venus 专用 UCSI/PD 驱动移植（ak3-susfs-17）

**问题**：本树 `drivers/usb/typec/ucsi/ucsi_glink.c` 是通用版（17,310 B），缺少小米私有 PD 协商逻辑。表现为：

```
typec_mode 只报 "Source attached (default current)"
/sys/class/qcom-battery/pd_verifed = 0
/sys/class/qcom-battery/adapter_id  = 00000000
usb input_current_limit             = 500000（被压在 USB 默认 0.5 A）
```

**移植**：改用 [`hushangda/android_kernel_xiaomi_sm8350_venus`](https://github.com/hushangda/android_kernel_xiaomi_sm8350_venus) `main`（同为 5.4.302）的版本（20,358 B），由 `scripts/venus-tune.sh` 在构建时应用（补丁 `scripts/venus-patches/v01-ucsi-glink.patch`）：

| 新增 | 作用 |
|---|---|
| PMIC GLINK 状态机保护（`removing` / `ready` / `PMIC_GLINK_STATE_DOWN`） | 避免 ADSP 未就绪时 UCSI 通信失败 → PD 协商不上 |
| `pr_cmd` / `dr_cmd` 改为 per-device | 修多实例竞争（原为 static 全局） |
| **小米私有 PR/DR 角色互换**（`UCSI_SET_PDR` / `UCSI_SET_UOR`） | 小米 55W / PPS 快充的协商前提 |
| `MI SMART INTERCHG` 日志 | 互换流程可观测 |

配套 `ucsi.h` / `ucsi.c` / `Makefile` / `Kconfig` 与本树**字节级一致**，属纯 `.c` 替换；`git apply --check` 正反向均通过，CI 门禁 `venus-tune verify: PASS`。

> ⚠️ 注意：即使 PD 协商成功，若电池温度高（>45 °C）或后台负载重，仍会触发 `thermal-level 15/16` 把电流压到 0.4 A 级 —— 那是热限流，与 PD 无关。

> **proc 读取死循环（ak3-susfs-19 修复）**：`fs/susfs.c` 的 `susfs_hide_modules_proc_read` / `susfs_hide_mounts_proc_read` 缺 `*ppos += ret`，导致用户态每次 `read()` 都拿到相同内容 → `cat /proc/susfs_hide_modules` 无限刷屏、管理器读列表卡死（表现为「隐藏模块名称 / 隐藏挂载前缀」显示不可用）。修复补丁：`scripts/venus-patches/v02-susfs-proc-ppos.patch`。

> **FinaSU 版本与内核（ak3-susfs-19 → 20）**：逐文件比对 v1.8.3 / v1.8.4 / v2.0.0 的 8 个关键内核文件（`kernel/Kbuild`、`core/init.c`、`supercall/perm.c`、`hook/lsm_hook.c`、`hook/setuid_hook.c`、`uapi/feature.h`、`uapi/ksu.h`、`extension/susfs.c`），**三者 md5 全部一致** —— v1.8.4 与 v2.0.0 均为 Manager/ksud 更新。`ak3-susfs-20` 仅把内核自报版本串从 `v1.8.3-562c7719` 更新为 **`v2.0.0-ca5a410`**，功能与 ak3-susfs-19 一致。管理器请单独安装 v2.0.0 APK。

> **分支对调的坑（ak3-susfs-17 → 18）**：17 构建时内核仓库 `tracepoint` 分支被重置到 12-04 的旧提交（`84d6bdb1`，SUSFS 2.3.0），而 CI 默认 `kernel_ref=tracepoint`，导致 17 实际编入旧内核 —— 管理器会显示「隐藏模块名称 / 隐藏挂载前缀 / AVC 伪装 / UID 探测屏蔽」不可用。18 已把 CI 默认改为 `kernel_ref=main`（`788ccf66`，SUSFS 2.4 全功能），并把 `tracepoint` 指回该提交。

### 八、SUSFS Inline 实验（su UID 2000 已修复，run111/run113 实测提权）

Inline 直调后端使用 `CONFIG_KSU_HOOK_SUSFS_INLINE=y`。历史上 Inline 下 `su -c id` 只返回 `uid=2000(shell)`；该问题已修复并写入 `inline-exp-su-uid2000` 分支，**run111** 与 **run113** 均在 Termux 实测 `su` → `uid=0(root)`、SELinux context `u:r:ksu:s0`。

**修复内容（内核 commit `8a2881dc`，3 个文件）**

| 文件 | 修复前 | 修复后 |
|---|---|---|
| `fs/exec.c`（`do_execveat_common`） | Inline 下 `susfs_is_current_proc_umounted()` 直接 `goto orig_flow`，被 SUSFS 隐藏的应用（如 Termux）执行 `su` 时根本进不到 sucompat | umounted 早退只对**非 `su` 候选**生效；basename 为 `su` 时仍进入 `ksu_handle_execveat()`，是否放行交由 sucompat 自己的授权检查 |
| `fs/open.c`（`do_faccessat`） | `ksu_handle_faccessat()` 命中后把 `/system/bin/su` **原地 `copy_to_user` 改写**成 `/system/bin/sh` | 不再触碰调用者内存：仅在内核内置 `ksu54_lookup_sh` 标记，随后用 `kern_path("/system/bin/sh")` 做查询替代 |
| `fs/stat.c`（`vfs_statx`） | 同上，`ksu_handle_stat()` 命中后 `copy_to_user` 改写路径 | 同上，改为 `kern_path()` 内部查询 |

**为什么旧补丁必然拿不到 root**：应用（Termux）先 `access()` / `stat()` 探测 `/system/bin/su`，旧补丁把应用自己那块字符串改成了 `/system/bin/sh`；应用随后拿**已被改写**的路径去 `execve()`，实际执行的是普通 shell —— 于是「su 有输出、UID 不变」，dmesg 里连 sucompat 都看不到。修复后探测只在内核侧替换查询目标，调用者路径保持原样。

**边界（ak3-susfs-21 起更新）**：`venus_defconfig` 已切到 `CONFIG_KSU_HOOK_SUSFS_INLINE=y`，**Inline 成为默认后端**；`ak3-susfs-21` 已实机验证开机 / `su` / SUSFS 路径隐藏。回滚包为 `ak3-susfs-20`（Tracepoint）。修复记录：[docs/inline-su-issue.md](docs/inline-su-issue.md)。
---

### 十、SUSFS 路径隐藏修复（v04，ak3-susfs-21 起）

**问题**：`susfs_is_inode_sus_path()` 第一行要求 `susfs_is_current_proc_umounted_app()`
（`test_thread_flag(TIF_PROC_UMOUNTED) && uid>=10000`）。该 TIF **只由 `sus_mount` 设置**，
而配置里 `mount_prefixes` 为空时它**从未置位** → 路径隐藏对所有进程失效：

```
dmesg: re-flag AS_FLAGS_SUS_PATH on '/data/adb'   ← inode 被标记了
       ↓
hook 里 susfs_is_inode_sus_path() → umounted_app=false → return false
       ↓
路径未被隐藏（检测工具能访问）
```

**修复**（对齐上游 v2.4 语义）：判据改为 `susfs_is_current_app_uid()`（仅 `uid % 100000 >= 10000`），
保留 per-inode uid 对比（`is_i_uid_not_allowed`）与独立 FUSE 分支。补丁：`scripts/venus-patches/v04-sus-path-no-tif.patch`。

**验证**：普通 app 视角（如 MT 管理器关闭 root 模式）访问 `/data/adb`、
`/storage/emulated/0/Download/advanced` 均返回 ENOENT；su / system_server（uid < 10000）不受影响。

**风险**：低 —— 只影响被标记的 4 个路径，开机关键进程（uid 0/1000/1013）不在影响范围。

## 构建

全部 workflow 都是 **`workflow_dispatch` 手动触发**，单次全量约 **28 分钟**，产物在 Actions artifact 与 Releases 里。

### Workflows

| 文件 | 作用 |
|---|---|
| `build-susfs.yml` | **现行主线**：FinaSU v1.8.2 + SUSFS 2.4.0 + preflight v2 + 功耗调优（PELT）+ 默认内嵌匹配版本 ksud（AK3 覆写旧版）；带 `disable_preinit` / `disable_susfs` 诊断开关，发布 `venus-test-<n>` |
| `build.yml` | 上一代主线：FinaSU + SUSFS（走 `susfs-setup.sh`，无 preflight v2 / 无版本对齐）+ 功耗调优，发布 `test-run-<n>` |
| `pure.yml` | 不带 root 的纯净内核（同样接功耗调优），用于排查与回退 |
| `pack.yml` / `pack-pure.yml` | 不重编，直接对已有 run 的 artifact 重新打 AK3 包 |
| `fix.yml` / `fix-v121.yml` | 历史构建线（preinit 二分、FinaSU v1.2.1 适配），保留作参考 |

### Scripts

| 文件 | 作用 |
|---|---|
| `scripts/preflight.sh` | **现行** 5.4 兼容层施工（头文件壳、`-include` 注入、桩函数对象迁移、前置校验） |
| `scripts/ksu54-compat.h` | 兼容头本体（被 `-include` 全局注入） |
| `scripts/susfs-setup.sh` | SUSFS 5.4 移植（接进 FinaSU 与内核树） |
| `scripts/susfs-version.sh` | SUSFS 版本对齐（v2.4.0 协议；兼容任意 `vX.Y.Z` 字符串，修 ctime 笔误） |
| `scripts/susfs-uname-proc.sh` | uname procfs 伪装：`/proc/version` 与 `/proc/sys/kernel/{osrelease,version}` 接到 SUSFS uname 缓冲，与 `uname(2)` 保持一致 |
| `scripts/power-tune.sh` | 默认 governor 改 `schedutil`（含 verify 模式） |
| `scripts/sched-tune.sh` | 应用 `scripts/sched-patches/*.patch`（幂等 + `git apply --check`；s4 已从默认列表移除） |
| `scripts/stability-tune.sh` | 应用 `scripts/stability-patches/*.patch` 的 5 项稳定性 backport（幂等 + verify 门禁） |
| `scripts/stability-patches/` | `s01-f2fs-node-nat-locks` / `s02-hrtimer-hotplug-online` / `s03-rt-pushable-self-ipi` / `s04-erofs-atomic-context` / `s05-zram-writeback-lock` |
| `scripts/sched-patches/` | `pelt-force` / `s1-input-boost-off` / `s2-io-is-busy-off` / `s4-sugov-damping` 四个补丁 |
| `scripts/venus-selftest.sh` | **刷完自检**：内核身份 / KSU feature / SELinux 域 / governor / zram / 电池 / 补丁日期 / 模块 / dmesg 异常扫描 / boot 备份，输出 PASS-WARN-FAIL 表 |
| `scripts/collect-logs.sh` | 一键收集日志打包 zip，给别人排错用（dmesg、logcat、pstore、ksud.log 全带） |
| `scripts/ak3-ksud.sh` | AK3 ksud 处理：内嵌时装/覆盖，不内嵌时删除设备旧版（防版本不匹配耗电） |
| `scripts/ksu-su-fallback.sh` | 内核侧 sucompat fallback（第一层保险） |
| `scripts/ksu54-compat.sh`、`scripts/ksu54-v121.sh` | 早期逐文件补丁版，历史·备用 |

> CI 里 `actions/checkout` 用 `path: ci`，所以脚本的真实路径是 `ci/scripts/*`（= 仓库 `scripts/*`）。

### 构建门禁

`ksu_handle_*`、`CONFIG_KSU`、`CONFIG_KSU_SUSFS_*`、`CONFIG_KPROBES` 这些符号**静默缺失**（`scripts/config` 不校验依赖，`olddefconfig` 阶段被丢弃且不报错）是踩过最深的坑之一。现在 workflow 在编译后会做一次硬门禁：逐项 grep `.config`，缺任一项就 `::error::` + 打印依赖诊断并 `exit 1`，绝不放出「能刷但没有 root」的产物。

---

## 刷完自检

刷完重启后建议先跑一遍自检，确认内核真的活了，而不是只看能不能开机：

```sh
curl -sL -o /sdcard/Download/venus-selftest.sh \
  https://raw.githubusercontent.com/C-L-Org/venus-kernel-finaisu/main/scripts/venus-selftest.sh
su -c 'sh /sdcard/Download/venus-selftest.sh'
```

输出一张 `PASS / WARN / FAIL / SKIP` 汇总表，详细报告落在 `/sdcard/Download/venus-selftest-<时间>.txt`。检查项：

> 想给别人看日志用 `scripts/collect-logs.sh`；想确认自己刷成功用 `scripts/venus-selftest.sh`。

---

## 踩坑速查

| 现象 | 原因 |
|---|---|
| **「安全 → 隐藏 SELinux 修改」灰掉 / 不可用** | `selinuxfs.c` 缺 `[SEL_ACCESS] = handle_sel_write_access`（FinaSU v1.8.2 的 Kbuild grep 检测五项，缺一即灰）；本树已补齐 |
| **`adb shell su` 返回 `uid=2000(shell)`** | FinaSU v1.8.2 默认 `allow_shell=false` + `shell_su_adb_only`；CI 已 patch `allow_shell=true` + `allowed_for_su` 放行 uid 2000 |
| **刷入后直接进 fastboot** | 2.4 的 SELinux 改动若直接改全局函数（`string_to_context_struct` / `security_compute_av_user`）会污染 init 早期路径；必须用新增独立函数（本树已按上游结构实现） |
| **卡一屏（开机 logo 卡死）** | 早期挂载前缀过滤用 `GFP_KERNEL` + `d_path()` 在 `namespace_lock` 内睡眠会死锁；现版本已改 `GFP_ATOMIC`，正常。其余卡一屏优先看下面两条 |
| 卡第一屏 / 黑屏重启 | 内核树 hook 调用点来自 v1.2.1 时代，却拼了 master 的实现（签名、符号名全对不上） |
| 卡小米 logo（recovery 可进、非 panic） | 默认 governor 设了 `schedutil` 却没应用 `pelt-force` 补丁：WALT util 信号路径早期挂死 → 应用 PELT 补丁，或回退 `conservative`/`performance` |
| FinaSU 报「获取 Root 失败」 | `/data/adb/ksud` 缺失 + Android 16 seccomp 拦 reboot syscall → 内核 fallback + AK3 内置 ksud 双保险 |
| 升级管理器后空载功耗升高（~2.6W，且 `avc` / `ksu54` 日志都不多） | 设备上的旧版 ksud 与新版管理器版本不匹配，后台反复重试 → 本仓库包默认内嵌匹配版本、刷入即覆盖；手动：`su -c 'rm -f /data/adb/ksud /data/adb/ksu/bin/ksud'` 后由管理器重装 |
| 刷完首次开机模块全失效、root 正常，重启两次才恢复 | 用了 `embed_ksud=false`：首次开机没有 ksud，模块（依赖 ksud 的 post-fs-data overlay 挂载）全部未加载；管理器装好匹配版本后需再重启一到两次。默认 `embed_ksud=true` 不会出现 |
| SUSFS 页只读 / `unknown_protocol` | 内核汇报的版本字符串 ≠ `v2.4.0` → `susfs-version.sh` 对齐（兼容任意 `vX.Y.Z`） |
| 管理器不识别 / 全功能不可用 | 管理器 APK 与内核内嵌签名/版本不对应（本包要求 FinaSU v1.8.2 管理器） |
| SUSFS 页面「隐藏模块名称 / 隐藏挂载前缀」不可用 | 管理器通过 `/proc/susfs_hide_*` 节点探测；builtin 已补节点（0666）。两项过滤均真实生效（模块名 /proc/modules、挂载前缀 /proc/mounts+mountinfo） |
| 春秋探测器报「zygote 有 selinuxfs 权限」 | 对 `/sys/fs/selinux/access` 的写没有按原生语义返回 `EACCES`（用了 `-EINVAL` 或随机化 type） |
| 春秋探测器报 `direct syscall and libc views disagree` | 对特权域也一律拒绝 → 只对非特权域拒绝 |
| 春秋报 `system_server execmem` / `zygote -> adb_data_file search` | type 层已拦住，探测器下探到 access 规则位 → `ksu54_mask_avd()` 掩码 |
| 探测器报 `adbd -> adbroot binder` | 该 allow 来自当前 ROM 的 `system_ext_sepolicy.cil`（`(allow adbd adbroot (binder (call)))`、`adbroot_service`），**不是本内核或 FinaSU 引入**；`selinux_hide` 只处理 KSU 自身的 type/access 探测，不负责删 ROM 策略 |
| 改了 SELinux 代码但行为没变、`dmesg \| grep ksu54` 全空 | `susfs-setup.sh` 中途退出，后续 step 未执行 → 检查 CI 日志有没有 `=== [SUSFS] step4g` |
| `fatal error: 'linux/pgtable.h' file not found` | 5.8 才拆出的头文件，5.4 没有 → 交给头文件法兜底 |
| `undefined symbol: ksu_handle_devpts` 等 | vendor 树仍带旧 hook，FinaSU 已不实现 → 补签名精确匹配的 stub |
| `-DKSU_NO_PREINIT` 不生效 | 调用方自己 extern 声明，仍产生外部引用 → 摘掉对象 + 真实空实现 |
| AK3 里 `chcon: not found` / `ls: invalid option -- Z` | osm0sis busybox 精简 → 已加守卫，不影响功能 |
| 编译出「无 root」的 Image | `CONFIG_KSU` 依赖被静默丢弃（缺 `CONFIG_KPROBES` / `CONFIG_EXT4_FS`）→ 已有硬门禁拦截 |

---

## 刷机风险提示

- 涉及 boot 分区，**刷前务必备份原厂 boot**
- 首次刷建议备好原厂 `boot.img` 或可进入的 TWRP，方便回滚
- 内核与 ROM 版本强相关，跨大版本 ROM 升级后可能需要重刷
- 卡第一屏时 kernel panic 往往来不及写 pstore，TWRP 里读不到日志属于正常现象，不是「没有线索」

---

## 目录结构

```
.github/workflows/     CI 定义
scripts/               构建、功耗调优与 AK3 脚本
  sched-patches/       schedutil / cpu-boost / WALT 补丁
  stability-patches/   f2fs / hrtimer / rt / erofs / zram backport
README.md              本文档
LICENSE                许可证
```

---

## 贡献者

| 贡献者 | 贡献 |
|---|---|
| **@cvbyisme** | 项目发起、内核 fork 维护、构建与实机验证 |
| **@LuNanzhi**（仓库共创者） | 关键贡献：preflight 兼容层思路、bugreport 定位、AK3 内置 ksud 可行路线与成功设备取证、功耗调优方案与实机二分、SUSFS 2.4.0 全功能移植与实机排错 |
| 肥鱼和鸡皮体 | 代码实现、CI 调试、文档撰写 |

---

## 参考仓库

- [LyraVoid/FinaSU](https://github.com/LyraVoid/FinaSU) —— root 实现（v1.8.3）
- [simonpunk/susfs4ksu](https://gitlab.com/simonpunk/susfs4ksu) —— SUSFS 上游（v2.4.0 pin `ec03d0c`）
- [MiYume0721/android_kernel_xiaomi_sm8350_miyume](https://github.com/MiYume0721/android_kernel_xiaomi_sm8350_miyume) —— 内核基线
- [osm0sis/AnyKernel3](https://github.com/osm0sis/AnyKernel3) —— AK3
- [hushangda/android_kernel_xiaomi_sm8350_venus](https://github.com/hushangda/android_kernel_xiaomi_sm8350_venus) —— venus 同源内核（5.4.302 `main` / 6.18.65 `6.18`）：本项目的 `ucsi_glink.c`（PD + 小米 PR/DR 互换）、5 项稳定性 backport 与 venus 6.18 移植均取自该仓库


---

## 注意（很重要）

- 从 **FinaSU 管理器** App 内刷写时，刷写器用 `magiskboot` 直接 patch boot 分区，**不执行 `update-binary`** —— 所以 AK3 脚本（含 ksud 清理）只在 **TWRP和KF** 下生效。
- 刷 boot 分区不会清掉 `/data/adb/ksud`，所以要更新或删除 ksud 必须靠 AK3 脚本（TWRP 刷入）或手动命令。
- 当前默认**内嵌匹配版本 ksud**：刷入时直接覆盖设备旧版，不存在「无 ksud 空窗」，模块第一次开机即正常；内核侧 `ksu-su-fallback` 仍然保留作为兜底。若手动选 `embed_ksud=false`，刷入时会删除旧版 ksud，首次开机模块会失效，管理器装好 ksud 后需重启两次恢复。
- **SUSFS 2.4.0 协议要求管理器为 FinaSU v1.8.2**；旧版管理器会显示「不支持 / 未知协议」。

---

## License

见 [LICENSE](LICENSE)。
