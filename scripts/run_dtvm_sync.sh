#!/bin/bash
# Copyright 2025 The Silkworm Authors
# SPDX-License-Identifier: Apache-2.0

# Script to run Silkworm with DTVM enabled.
# This script runs ./cmd/silkworm with no extra arguments.

TARGET_BLOCKS=150000
SCRIPT_DIR=$(dirname "$(readlink -f "$0")")
PROJECT_ROOT=$(dirname "$SCRIPT_DIR")
DATADIR="${PROJECT_ROOT}/silkworm_data/silkworm_mainnet_dtvm"
SILKWORM_CMD="${PROJECT_ROOT}/build/cmd/silkworm"
DTVM_LIB="${PROJECT_ROOT}/libdtvmapi.so"

CLEAN=""
WATCH=""
for arg in "$@"; do
    case $arg in
        --clean) CLEAN="--clean" ;;
        --watch) WATCH="--watch" ;;
    esac
done

# Validate that DTVM library exists
if [ ! -f "$DTVM_LIB" ]; then
    echo "Error: DTVM library not found at $DTVM_LIB"
    exit 1
fi

# Validate that silkworm binary exists
if [ ! -f "$SILKWORM_CMD" ]; then
    echo "Error: Silkworm binary not found at $SILKWORM_CMD"
    exit 1
fi

if [ "$CLEAN" == "--clean" ]; then
    echo "Cleaning up old data directory at $DATADIR"
    rm -rf "$DATADIR"
else
    echo "Resuming sync with existing data directory at $DATADIR (pass --clean to start fresh)"
fi
mkdir -p "$DATADIR"

LOG_FILE="${DATADIR}/silkworm.log"

# Set DTVM environment
export SILKWORM_EVM="${DTVM_LIB},mode=multipass"
export STOP_AT_BLOCK=150000

if [ -n "$WATCH" ]; then
    echo "Starting Silkworm with DTVM (watch mode - will stop at block $TARGET_BLOCKS)"
    echo "Using SILKWORM_EVM=$SILKWORM_EVM"

    cd "$PROJECT_ROOT"
    ./build/cmd/silkworm > "$LOG_FILE" 2>&1 &
    SILKWORM_PID=$!

    echo "Silkworm node started with PID: $SILKWORM_PID"
    echo "Tailing log file at $LOG_FILE..."

    tail -f "$LOG_FILE" | while read -r line; do
        echo "$line"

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
    echo "DTVM sync test completed."
else
    echo "Starting Silkworm with DTVM (background mode)"
    echo "Using SILKWORM_EVM=$SILKWORM_EVM"

    cd "$PROJECT_ROOT"
    nohup ./build/cmd/silkworm > "$LOG_FILE" 2>&1 &
    SILKWORM_PID=$!

    echo "$SILKWORM_PID" > "$DATADIR/silkworm.pid"
    echo "Silkworm started with PID: $SILKWORM_PID"
    echo "Log file: $LOG_FILE"
    echo "To monitor: tail -f $LOG_FILE"
    echo "To stop: kill \$(cat $DATADIR/silkworm.pid)"
    exit 0
fi
