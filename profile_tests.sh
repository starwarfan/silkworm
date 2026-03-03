#!/bin/bash
# Profile ethereum test execution time per subdirectory
# Compares evmone baseline vs DTVM interpreter

SILKWORM_DIR="/home/admin/cl507523/antchain/silkworm"
TESTS_ROOT="$SILKWORM_DIR/third_party/ethereum-tests"
ETHEREUM_BIN="$SILKWORM_DIR/build/cmd/test/ethereum"
DTVM_LIB="/home/admin/cl507523/antchain/DTVM_github/build/lib/libdtvmapi.so"
TMPDIR="/tmp/eth_test_profile"
RESULTS_FILE="$SILKWORM_DIR/profile_results.csv"

rm -rf "$TMPDIR"
mkdir -p "$TMPDIR"

echo "directory,json_files,evmone_time_ms,dtvm_interp_time_ms,slowdown_ratio" > "$RESULTS_FILE"

run_test_dir() {
    local test_subdir="$1"
    local label="$2"
    local vm_env="$3"

    local tmptest="$TMPDIR/run_$$"
    rm -rf "$tmptest"
    mkdir -p "$tmptest/BlockchainTests/GeneralStateTests"
    ln -s "$TESTS_ROOT/BlockchainTests/GeneralStateTests/$test_subdir" \
          "$tmptest/BlockchainTests/GeneralStateTests/$test_subdir"

    local start_ms=$(date +%s%3N)
    if [ -z "$vm_env" ]; then
        unset SILKWORM_EVM
        "$ETHEREUM_BIN" --tests "$tmptest" --threads 1 > /dev/null 2>&1
    else
        SILKWORM_EVM="$vm_env" \
        LD_LIBRARY_PATH=/home/admin/cl507523/antchain/DTVM_github/build/lib:$LD_LIBRARY_PATH \
        "$ETHEREUM_BIN" --tests "$tmptest" --threads 1 > /dev/null 2>&1
    fi
    local end_ms=$(date +%s%3N)
    local elapsed=$((end_ms - start_ms))
    rm -rf "$tmptest"
    echo "$elapsed"
}

DIRS=$(ls "$TESTS_ROOT/BlockchainTests/GeneralStateTests/" | sort)

# Also test other top-level dirs
echo "=== Profiling top-level non-GeneralStateTests dirs ==="
for topdir in InvalidBlocks TransitionTests ValidBlocks; do
    if [ -d "$TESTS_ROOT/BlockchainTests/$topdir" ]; then
        tmptest="$TMPDIR/run_top_$$"
        rm -rf "$tmptest"
        mkdir -p "$tmptest/BlockchainTests"
        ln -s "$TESTS_ROOT/BlockchainTests/$topdir" "$tmptest/BlockchainTests/$topdir"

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

        nfiles=$(find "$TESTS_ROOT/BlockchainTests/$topdir" -name "*.json" | wc -l)
        if [ "$evmone_ms" -gt 0 ]; then
            ratio=$(echo "scale=2; $dtvm_ms / $evmone_ms" | bc)
        else
            ratio="N/A"
        fi
        echo "BT/$topdir,$nfiles,$evmone_ms,$dtvm_ms,$ratio" >> "$RESULTS_FILE"
        echo "BT/$topdir: evmone=${evmone_ms}ms dtvm=${dtvm_ms}ms ratio=${ratio}x (${nfiles} files)"
        rm -rf "$tmptest"
    fi
done

# Also time DifficultyTests and TransactionTests
for topdir in DifficultyTests TransactionTests; do
    if [ -d "$TESTS_ROOT/$topdir" ]; then
        tmptest="$TMPDIR/run_top_$$"
        rm -rf "$tmptest"
        mkdir -p "$tmptest"
        ln -s "$TESTS_ROOT/$topdir" "$tmptest/$topdir"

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

        nfiles=$(find "$TESTS_ROOT/$topdir" -name "*.json" | wc -l)
        if [ "$evmone_ms" -gt 0 ]; then
            ratio=$(echo "scale=2; $dtvm_ms / $evmone_ms" | bc)
        else
            ratio="N/A"
        fi
        echo "$topdir,$nfiles,$evmone_ms,$dtvm_ms,$ratio" >> "$RESULTS_FILE"
        echo "$topdir: evmone=${evmone_ms}ms dtvm=${dtvm_ms}ms ratio=${ratio}x (${nfiles} files)"
        rm -rf "$tmptest"
    fi
done

echo ""
echo "=== Profiling GeneralStateTests subdirectories ==="
for dir in $DIRS; do
    nfiles=$(find "$TESTS_ROOT/BlockchainTests/GeneralStateTests/$dir" -name "*.json" | wc -l)
    
    evmone_ms=$(run_test_dir "$dir" "evmone" "")
    dtvm_ms=$(run_test_dir "$dir" "dtvm_interp" "$DTVM_LIB,mode=interpreter")

    if [ "$evmone_ms" -gt 0 ]; then
        ratio=$(echo "scale=2; $dtvm_ms / $evmone_ms" | bc)
    else
        ratio="N/A"
    fi

    echo "GST/$dir,$nfiles,$evmone_ms,$dtvm_ms,$ratio" >> "$RESULTS_FILE"
    echo "GST/$dir: evmone=${evmone_ms}ms dtvm=${dtvm_ms}ms ratio=${ratio}x (${nfiles} files)"
done

echo ""
echo "=== Results saved to $RESULTS_FILE ==="
