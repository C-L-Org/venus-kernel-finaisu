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
[ "$FAIL" -eq 0 ] && echo "venus-tune $MODE: PASS" || exit 1
