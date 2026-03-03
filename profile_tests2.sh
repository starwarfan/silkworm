#!/bin/bash
# Profile ethereum test execution time per subdirectory using actual copies

SILKWORM_DIR="/home/admin/cl507523/antchain/silkworm"
TESTS_ROOT="$SILKWORM_DIR/third_party/ethereum-tests"
ETHEREUM_BIN="$SILKWORM_DIR/build/cmd/test/ethereum"
DTVM_LIB="/home/admin/cl507523/antchain/DTVM_github/build/lib/libdtvmapi.so"
TMPDIR="/tmp/eth_test_profile"
RESULTS_FILE="$SILKWORM_DIR/profile_results.csv"

rm -rf "$TMPDIR"
echo "directory,json_files,evmone_time_ms,dtvm_interp_time_ms,abs_diff_ms" > "$RESULTS_FILE"

run_gst_subdir() {
    local subdir="$1"
    local src="$TESTS_ROOT/BlockchainTests/GeneralStateTests/$subdir"
    local tmptest="$TMPDIR/run"
    
    rm -rf "$tmptest"
    mkdir -p "$tmptest/BlockchainTests/GeneralStateTests/$subdir"
    cp -r "$src"/* "$tmptest/BlockchainTests/GeneralStateTests/$subdir/" 2>/dev/null

    local nfiles=$(find "$tmptest/BlockchainTests/GeneralStateTests/$subdir" -name "*.json" | wc -l)

    # evmone
    local start_ms=$(date +%s%3N)
    unset SILKWORM_EVM
    "$ETHEREUM_BIN" --tests "$tmptest" --threads 1 > /dev/null 2>&1
    local end_ms=$(date +%s%3N)
    local evmone_ms=$((end_ms - start_ms))

    # DTVM interpreter
    start_ms=$(date +%s%3N)
    SILKWORM_EVM="$DTVM_LIB,mode=interpreter" \
    LD_LIBRARY_PATH=/home/admin/cl507523/antchain/DTVM_github/build/lib:$LD_LIBRARY_PATH \
    "$ETHEREUM_BIN" --tests "$tmptest" --threads 1 > /dev/null 2>&1
    end_ms=$(date +%s%3N)
    local dtvm_ms=$((end_ms - start_ms))

    local diff=$((dtvm_ms - evmone_ms))

    echo "GST/$subdir,$nfiles,$evmone_ms,$dtvm_ms,$diff" >> "$RESULTS_FILE"
    echo "GST/$subdir: evmone=${evmone_ms}ms dtvm=${dtvm_ms}ms diff=${diff}ms (${nfiles} files)"

    rm -rf "$tmptest"
}

echo "=== Profiling GeneralStateTests subdirectories ==="

for dir in $(ls "$TESTS_ROOT/BlockchainTests/GeneralStateTests/" | sort); do
    run_gst_subdir "$dir"
done

echo ""

# Also profile other BlockchainTests subdirs
for topdir in InvalidBlocks TransitionTests ValidBlocks; do
    if [ -d "$TESTS_ROOT/BlockchainTests/$topdir" ]; then
        tmptest="$TMPDIR/run"
        rm -rf "$tmptest"
        mkdir -p "$tmptest/BlockchainTests/$topdir"
        cp -r "$TESTS_ROOT/BlockchainTests/$topdir"/* "$tmptest/BlockchainTests/$topdir/"
        nfiles=$(find "$tmptest/BlockchainTests/$topdir" -name "*.json" | wc -l)

        start_ms=$(date +%s%3N)
        unset SILKWORM_EVM
        "$ETHEREUM_BIN" --tests "$tmptest" --threads 1 > /dev/null 2>&1
        end_ms=$(date +%s%3N)
        evmone_ms=$((end_ms - start_ms))

        start_ms=$(date +%s%3N)
        SILKWORM_EVM="$DTVM_LIB,mode=interpreter" \
        LD_LIBRARY_PATH=/home/admin/cl507523/antchain/DTVM_github/build/lib:$LD_LIBRARY_PATH \
        "$ETHEREUM_BIN" --tests "$tmptest" --threads 1 > /dev/null 2>&1
        end_ms=$(date +%s%3N)
        dtvm_ms=$((end_ms - start_ms))

        diff=$((dtvm_ms - evmone_ms))
        echo "BT/$topdir,$nfiles,$evmone_ms,$dtvm_ms,$diff" >> "$RESULTS_FILE"
        echo "BT/$topdir: evmone=${evmone_ms}ms dtvm=${dtvm_ms}ms diff=${diff}ms (${nfiles} files)"
        rm -rf "$tmptest"
    fi
done

echo ""
echo "=== Done. Results: $RESULTS_FILE ==="
echo ""
echo "=== Top slowdowns by absolute difference ==="
sort -t, -k5 -n -r "$RESULTS_FILE" | head -20
