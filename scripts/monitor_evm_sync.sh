#!/bin/bash

# 目录设置
DATADIR="/home/admin/cl507523/antchain/silkworm/silkworm_data/silkworm_mainnet_evmone"
LOGFILE="$DATADIR/silkworm.log"

# 检查进度函数
check_progress() {
    echo "====== $(date) ======"

    # 检查进程是否在运行
    if pgrep -f "silkworm.*datadir.*silkworm_mainnet_evmone" > /dev/null; then
        echo "✓ Silkworm进程正在运行"
    else
        echo "✗ Silkworm进程未运行"
        return
    fi

    # 获取快照下载进度
    SNAPSHOT_PROGRESS=$(tail -n 20 "$LOGFILE" | grep "SnapshotSync: download progress:" | tail -n 1)
    if [ -n "$SNAPSHOT_PROGRESS" ]; then
        echo "快照进度: $SNAPSHOT_PROGRESS"
    fi

    # 获取已完成的快照数
    COMPLETED=$(grep -c "download completed for:" "$LOGFILE" 2>/dev/null || echo "0")
    echo "已下载快照数: $COMPLETED/462"

    # 检查是否开始执行区块
    BLOCK_HEIGHT=$(tail -n 100 "$LOGFILE" | grep "BM: Block" | tail -n 1 | grep -o "chain [0-9]*" | grep -o "[0-9]*")
    if [ -n "$BLOCK_HEIGHT" ]; then
        echo "当前区块号: $BLOCK_HEIGHT"
    fi

    # 检查数据目录大小
    SIZE=$(du -sh "$DATADIR" 2>/dev/null | cut -f1)
    echo "数据目录大小: $SIZE"

    echo ""
}

# 持续监控或单次检查
if [ "$1" = "--watch" ]; then
    echo "开始监控 silkworm evmone 同步进度..."
    echo "按 Ctrl+C 退出"
    echo ""
    while true; do
        check_progress
        sleep 30
    done
else
    check_progress
fi