#!/bin/bash
# venus-tune.sh - Venus 设备专用驱动移植(构建时应用到内核树)
# 用法: bash scripts/venus-tune.sh <kernel_dir> [verify]
# 来源: hushangda/android_kernel_xiaomi_sm8350_venus @ main (5.4.302, 同版本)
#   v01-ucsi-glink : ucsi_glink.c 移植
#     - PMIC GLINK 状态机保护(removing/ready/STATE_DOWN), 避免 ADSP 未就绪时 UCSI 通信失败
#     - 小米私有 PR/DR 角色互换(UCSI_SET_PDR / UCSI_SET_UOR), 55W/PPS 快充需要
#     配套 ucsi.h/ucsi.c/Makefile/Kconfig 与上游本树字节级一致, 只有 .c 不同
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PATCH_DIR="$SCRIPT_DIR/venus-patches"
KERNEL_DIR="${1:?usage: venus-tune.sh <kernel_dir> [verify]}"
MODE="${2:-apply}"
PATCHES="v01-ucsi-glink.patch v02-susfs-proc-ppos.patch v03-exec-fd-leak.patch v04-sus-path-no-tif.patch"
is_applied() { git -C "$KERNEL_DIR" apply --check --reverse "$PATCH_DIR/$1" >/dev/null 2>&1; }
FAIL=0
for p in $PATCHES; do
    if [ "$MODE" = "verify" ]; then
        if is_applied "$p"; then echo "venus gate: $p applied - OK"; else echo "::error::$p NOT applied"; FAIL=1; fi
        continue
    fi
    if is_applied "$p"; then echo "venus: $p already applied, skip"
    elif git -C "$KERNEL_DIR" apply --check "$PATCH_DIR/$p" >/dev/null 2>&1; then
        git -C "$KERNEL_DIR" apply "$PATCH_DIR/$p" && echo "venus: applied $p" || FAIL=1
    else echo "::error::$p does not apply (kernel tree drift?)"; FAIL=1; fi
done

# ---- 内核配置层调优(B 档, 最保守口径) ----
# 2026-11-07 run30 卡顿排查结论里只采纳这一条：
#   内核树 CONFIG_LRU_GEN=y 但 LRU_GEN_ENABLED 未开 => MGLRU 实际没有生效，
#   仍在用传统两级 LRU，内存压力下回收抖动可能导致偶发卡顿。
# 这里在 apply 模式打开 LRU_GEN_ENABLED，改的是 arch/arm64/configs/venus_defconfig，
# 之后 make venus_defconfig 会自然带进 out/.config，不再依赖 workflow 手写 ./scripts/config。
#
# 明确不动 INIT_ON_ALLOC_DEFAULT_ON 与 DEBUG_LIST：
#   前者是"分配即清零"的信息泄漏硬化，后者是链表完整性调试检查；关掉属于性能换安全，
#   且本仓库没有实机对比数据支撑收益，等单独评估后再决定，verify 里只打印当前状态。
DEFCONFIG="$KERNEL_DIR/arch/arm64/configs/venus_defconfig"
if [ -f "$DEFCONFIG" ]; then
    if [ "$MODE" = "verify" ]; then
        grep -qx 'CONFIG_LRU_GEN_ENABLED=y' "$DEFCONFIG" \
            || { echo "::error::CONFIG_LRU_GEN_ENABLED=y missing in venus_defconfig (MGLRU 未生效)"; FAIL=1; }
        echo "venus-tune config gate: MGLRU enabled"
        # 下面只是把当前 hardening 状态打出来，不作门禁
        grep -qx 'CONFIG_INIT_ON_ALLOC_DEFAULT_ON=y' "$DEFCONFIG" \
            && echo "::warning::INIT_ON_ALLOC_DEFAULT_ON=y 保持开启(硬化, 本轮不改)"
        grep -qx 'CONFIG_DEBUG_LIST=y' "$DEFCONFIG" \
            && echo "::warning::DEBUG_LIST=y 保持开启(调试检查, 本轮不改)"
    else
        if [ -x "$KERNEL_DIR/scripts/config" ]; then
            # 内核 defconfig 最后一行可能没有结尾换行，scripts/config 追加新符号时会直接
            # 粘在上一行尾部（实测 CONFIG_SOCK_MAP=yCONFIG_LRU_GEN_ENABLED=y），
            # 导致后续 grep '^CONFIG_LRU_GEN_ENABLED=y' 永远匹配不到。先补齐换行。
            if [ -n "$(tail -c 1 "$DEFCONFIG")" ]; then
                printf '\n' >> "$DEFCONFIG"
            fi
            "$KERNEL_DIR/scripts/config" --file "$DEFCONFIG" \
                --enable LRU_GEN \
                --enable LRU_GEN_ENABLED \
                && echo "venus-tune: MGLRU enabled (venus_defconfig)"
        else
            echo "::warning::$KERNEL_DIR/scripts/config not executable, skip config tweaks"
        fi
    fi
else
    echo "::warning::$DEFCONFIG missing, skip config tweaks"
fi

[ "$FAIL" -eq 0 ] && echo "venus-tune $MODE: PASS" || exit 1