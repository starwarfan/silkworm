#!/bin/bash
# Profile individual test files within a directory

SILKWORM_DIR="/home/admin/cl507523/antchain/silkworm"
TESTS_ROOT="$SILKWORM_DIR/third_party/ethereum-tests"
ETHEREUM_BIN="$SILKWORM_DIR/build/cmd/test/ethereum"
DTVM_LIB="/home/admin/cl507523/antchain/DTVM_github/build/lib/libdtvmapi.so"
TMPDIR="/tmp/eth_test_single"
SUBDIR="$1"

echo "=== Profiling individual files in $SUBDIR ==="

for jsonfile in "$TESTS_ROOT/BlockchainTests/GeneralStateTests/$SUBDIR"/*.json; do
    fname=$(basename "$jsonfile")
    
    tmptest="$TMPDIR/run"
    rm -rf "$tmptest"
    mkdir -p "$tmptest/BlockchainTests/GeneralStateTests/$SUBDIR"
    cp "$jsonfile" "$tmptest/BlockchainTests/GeneralStateTests/$SUBDIR/"

    # evmone
    start_ms=$(date +%s%3N)
    unset SILKWORM_EVM
    "$ETHEREUM_BIN" --tests "$tmptest" --threads 1 > /dev/null 2>&1
    end_ms=$(date +%s%3N)
    evmone_ms=$((end_ms - start_ms))

    # DTVM interpreter
    start_ms=$(date +%s%3N)
    SILKWORM_EVM="$DTVM_LIB,mode=interpreter" \
    LD_LIBRARY_PATH=/home/admin/cl507523/antchain/DTVM_github/build/lib:$LD_LIBRARY_PATH \
    "$ETHEREUM_BIN" --tests "$tmptest" --threads 1 > /dev/null 2>&1
    end_ms=$(date +%s%3N)
    dtvm_ms=$((end_ms - start_ms))

    diff=$((dtvm_ms - evmone_ms))
    if [ "$evmone_ms" -gt 0 ]; then
        ratio=$((dtvm_ms * 100 / evmone_ms))
        ratio_str="${ratio}%"
    else
        ratio_str="N/A"
    fi
    echo "$fname: evmone=${evmone_ms}ms dtvm=${dtvm_ms}ms diff=${diff}ms ratio=${ratio_str}"
    rm -rf "$tmptest"
done
