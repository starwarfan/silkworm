#!/bin/bash

# Script to verify syncing the first 10,000 blocks of Mainnet using different EVMs.
# Supported modes: evmone, dtvm_interpreter, dtvm_multipass

MODE=$1
TARGET_BLOCKS=100000
SCRIPT_DIR=$(dirname "$(readlink -f "$0")")
PROJECT_ROOT=$(dirname "$SCRIPT_DIR")
DATADIR="${PROJECT_ROOT}/silkworm_data/silkworm_mainnet_${MODE}"
SILKWORM_CMD="${PROJECT_ROOT}/build/cmd/silkworm"
# Note: Ensure this path is correct relative to where you build DTVM, or export DTVM_LIB from outside
DTVM_LIB="${PROJECT_ROOT}/libdtvmapi.so"

CLEAN=$2

if [ -z "$MODE" ]; then
    echo "Usage: $0 [evmone|dtvm_interpreter|dtvm_multipass] [--clean]"
    exit 1
fi

EVM_ENV=""
if [ "$MODE" == "dtvm_interpreter" ]; then
    EVM_ENV="${DTVM_LIB},mode=interpreter"
elif [ "$MODE" == "dtvm_multipass" ]; then
    EVM_ENV="${DTVM_LIB},mode=multipass"
elif [ "$MODE" == "evmone" ]; then
    EVM_ENV="" # Native evmone
else
    echo "Invalid mode: $MODE"
    echo "Supported modes: evmone, dtvm_interpreter, dtvm_multipass"
    exit 1
fi

if [ "$CLEAN" == "--clean" ]; then
    echo "Cleaning up old data directory at $DATADIR"
    rm -rf "$DATADIR"
else
    echo "Resuming sync with existing data directory at $DATADIR (pass --clean as 2nd arg to start fresh)"
fi
mkdir -p "$DATADIR"

echo "Starting Silkworm node in mode: $MODE"
if [ -n "$EVM_ENV" ]; then
    echo "Using SILKWORM_EVM=$EVM_ENV"
    export SILKWORM_EVM="$EVM_ENV"
else
    echo "Using built-in evmone"
    unset SILKWORM_EVM
fi

LOG_FILE="${DATADIR}/silkworm.log"
$SILKWORM_CMD --chain mainnet --datadir "$DATADIR" --prune=hrtc --prune.h.older=1000 --prune.r.older=1000 --maxpeers=50 > "$LOG_FILE" 2>&1 &
SILKWORM_PID=$!

echo "Silkworm node started with PID: $SILKWORM_PID"
echo "Tailing log file at $LOG_FILE to monitor progress (Target: $TARGET_BLOCKS blocks)..."

# Tailing logs and checking block number
tail -f "$LOG_FILE" | while read -r line; do
    echo "$line"
    
    # Try to extract a block number or height from the log line
    # Common log patterns: "height=10000", "block=10000", "to_block=10000"
    NUM=$(echo "$line" | grep -o -E '(height|block|to_block|block_num)=[0-9]+' | head -n1 | cut -d'=' -f2)
    
    if [ -n "$NUM" ]; then
        if [ "$NUM" -ge "$TARGET_BLOCKS" ]; then
            echo "=========================================================="
            echo "Target block $TARGET_BLOCKS reached (detected $NUM)!"
            echo "Stopping Silkworm..."
            echo "=========================================================="
            kill -SIGINT $SILKWORM_PID
            break
        fi
    fi
done

wait $SILKWORM_PID
echo "Silkworm node stopped successfully."
echo "Sync test for $MODE completed."
