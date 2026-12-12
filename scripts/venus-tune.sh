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

# ---- 内核配置层调优(B 档) ----
# 沿用 2026-11-07 run30 卡顿排查结论(原先散落在 .github/workflows/build-susfs.yml 里,
# 随 master 分支一起弃用)：
#   1) 内核树 CONFIG_LRU_GEN=y 但 LRU_GEN_ENABLED 未开 => MGLRU 实际没有生效
#   2) INIT_ON_ALLOC_DEFAULT_ON=y 使每次分配都清零, 高频分配场景有可见开销
#   3) DEBUG_LIST 属调试期开销, 发布内核不需要
# 这里改的是 arch/arm64/configs/venus_defconfig, 之后 make venus_defconfig 会自然带进
# out/.config, 不再依赖 workflow 里手写 ./scripts/config。
# 取舍说明：关 INIT_ON_ALLOC / DEBUG_LIST 会牺牲对应 hardening, 属于性能换安全,
# 若某天要回退, 删掉下面四条 --enable/--disable 即可。
DEFCONFIG="$KERNEL_DIR/arch/arm64/configs/venus_defconfig"
if [ -f "$DEFCONFIG" ]; then
    if [ "$MODE" = "verify" ]; then
        grep -qx 'CONFIG_LRU_GEN_ENABLED=y' "$DEFCONFIG" \
            || { echo "::error::CONFIG_LRU_GEN_ENABLED=y missing in venus_defconfig (MGLRU 未生效)"; FAIL=1; }
        grep -qx 'CONFIG_INIT_ON_ALLOC_DEFAULT_ON=y' "$DEFCONFIG" \
            && { echo "::error::CONFIG_INIT_ON_ALLOC_DEFAULT_ON=y still enabled"; FAIL=1; }
        grep -qx 'CONFIG_DEBUG_LIST=y' "$DEFCONFIG" \
            && { echo "::error::CONFIG_DEBUG_LIST=y still enabled"; FAIL=1; }
        echo "venus-tune config gate: checked"
    else
        if [ -x "$KERNEL_DIR/scripts/config" ]; then
            "$KERNEL_DIR/scripts/config" --file "$DEFCONFIG" \
                --enable LRU_GEN \
                --enable LRU_GEN_ENABLED \
                --disable INIT_ON_ALLOC_DEFAULT_ON \
                --disable DEBUG_LIST \
                && echo "venus-tune: MGLRU enabled, init_on_alloc/DEBUG_LIST off (venus_defconfig)"
        else
            echo "::warning::$KERNEL_DIR/scripts/config not executable, skip config tweaks"
        fi
    fi
else
    echo "::warning::$DEFCONFIG missing, skip config tweaks"
fi

[ "$FAIL" -eq 0 ] && echo "venus-tune $MODE: PASS" || exit 1