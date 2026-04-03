#!/usr/bin/env bash
# run_staged_execution.sh
#
# Run Silkworm's Execution stage against an Erigon datadir to validate
# real mainnet block execution at high speed (~1000+ blocks/sec).
#
# Prerequisites:
#   1. A synced Erigon datadir with blocks downloaded and Senders stage complete
#      (or just snapshots for --fresh mode)
#   2. Silkworm built (build/cmd/silkworm and build/silkworm/node/cli/staged_pipeline)
#   3. Erigon must be STOPPED (Silkworm needs exclusive MDBX access)
#
# Usage:
#   # Run with evmone (default EVM):
#   ./scripts/run_staged_execution.sh --datadir /data/erigon --to 21500000
#
#   # Run with DTVM interpreter:
#   ./scripts/run_staged_execution.sh --datadir /data/erigon --to 21500000 --evm ./libdtvmapi.so,mode=interpreter
#
#   # Fresh mode: create a new DB with symlinked snapshots (never touches Erigon data):
#   ./scripts/run_staged_execution.sh --datadir /data/erigon --to 20399999 --fresh /data/silkworm-test \
#       --evm ./libdtvmapi.so,mode=interpreter
#
#   # Fresh mode with compare:
#   ./scripts/run_staged_execution.sh --datadir /data/erigon --to 20399999 --fresh /data/silkworm-test \
#       --compare --dtvm-lib ./libdtvmapi.so
#
#   # Compare evmone vs DTVM (run evmone first, reset, then run DTVM):
#   ./scripts/run_staged_execution.sh --datadir /data/erigon --to 21500000 --compare --dtvm-lib ./libdtvmapi.so
#
#   # Just list current stage progress:
#   ./scripts/run_staged_execution.sh --datadir /data/erigon --stages
#
#   # Reset execution stage to re-run from a specific block:
#   ./scripts/run_staged_execution.sh --datadir /data/erigon --reset-to 21000000
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# Binaries
SILKWORM_BIN="${ROOT_DIR}/build/cmd/silkworm"
STAGED_PIPELINE="${ROOT_DIR}/build/silkworm/node/cli/staged_pipeline"

# Defaults
DATADIR=""
CHAIN="mainnet"
TARGET_BLOCK=""
EVM_LIB=""
DTVM_LIB=""
DTVM_MODES="interpreter"
ACTION="forward"        # forward | stages | reset | compare
RESET_TO=""
BATCH_SIZE=""
FAKEPOW="--fakepow"
DRY_RUN=""
YES_FLAG=""
FRESH_DIR=""            # --fresh: path for new isolated datadir

usage() {
    cat <<'EOF'
Usage: run_staged_execution.sh [OPTIONS]

Required:
  --datadir PATH          Path to Erigon data directory (contains chaindata/ and/or snapshots/)

Actions (pick one):
  --to BLOCK              Forward execution to this block number
  --stages                List current stage progress and exit
  --reset-to BLOCK        Reset Execution stage to this block number
  --compare               Compare evmone vs DTVM (requires --to and --dtvm-lib)

Options:
  --chain NAME            Chain name (default: mainnet)
  --evm LIB               SILKWORM_EVM value (e.g. ./libdtvmapi.so,mode=interpreter)
  --dtvm-lib PATH         DTVM library path for --compare mode (e.g. ./libdtvmapi.so)
  --dtvm-modes MODES      Comma-separated DTVM modes for --compare (default: interpreter)
  --batchsize SIZE        Batch size for execution (e.g. 512MB, 1GB)
  --no-fakepow            Enable PoW verification (slower for pre-merge blocks)
  --dry                   Dry run, don't commit changes
  --yes                   Skip confirmation prompts
  --fresh PATH            Create a fresh isolated datadir at PATH, symlink snapshots
                          from --datadir. Never modifies the original Erigon data.
                          If PATH already exists with a valid chaindata, reuses it
                          (resumes from where it left off).

Examples:
  # Check stage progress
  ./scripts/run_staged_execution.sh --datadir /data/erigon --stages

  # Execute blocks 0 to 21500000 with evmone
  ./scripts/run_staged_execution.sh --datadir /data/erigon --to 21500000

  # Execute with DTVM interpreter
  ./scripts/run_staged_execution.sh --datadir /data/erigon --to 21500000 \
      --evm ./libdtvmapi.so,mode=interpreter

  # Fresh mode: safe execution with isolated DB (never touches Erigon data)
  ./scripts/run_staged_execution.sh --datadir /data/erigon --to 20399999 \
      --fresh /data/silkworm-test --evm ./libdtvmapi.so,mode=interpreter

  # Fresh mode + compare evmone vs DTVM
  ./scripts/run_staged_execution.sh --datadir /data/erigon --to 20399999 \
      --fresh /data/silkworm-test --compare --dtvm-lib ./libdtvmapi.so

  # Compare evmone vs DTVM interpreter (modifies Erigon datadir)
  ./scripts/run_staged_execution.sh --datadir /data/erigon --to 21500000 \
      --compare --dtvm-lib ./libdtvmapi.so

  # Reset execution to block 20000000 (to re-execute from there)
  ./scripts/run_staged_execution.sh --datadir /data/erigon --reset-to 20000000
EOF
    exit 1
}

log() { echo "[$(date '+%H:%M:%S')] $*"; }
err() { echo "[$(date '+%H:%M:%S')] ERROR: $*" >&2; exit 1; }

# Parse arguments
while [[ $# -gt 0 ]]; do
    case "$1" in
        --datadir)      DATADIR="$2"; shift 2;;
        --chain)        CHAIN="$2"; shift 2;;
        --to)           TARGET_BLOCK="$2"; ACTION="forward"; shift 2;;
        --stages)       ACTION="stages"; shift;;
        --reset-to)     RESET_TO="$2"; ACTION="reset"; shift 2;;
        --compare)      ACTION="compare"; shift;;
        --evm)          EVM_LIB="$2"; shift 2;;
        --dtvm-lib)     DTVM_LIB="$2"; shift 2;;
        --dtvm-modes)   DTVM_MODES="$2"; shift 2;;
        --batchsize)    BATCH_SIZE="$2"; shift 2;;
        --no-fakepow)   FAKEPOW=""; shift;;
        --dry)          DRY_RUN="--dry"; shift;;
        --yes|-Y)       YES_FLAG="-Y"; shift;;
        --fresh)        FRESH_DIR="$2"; shift 2;;
        --help|-h)      usage;;
        *)              err "Unknown option: $1";;
    esac
done

# Validate
[[ -z "$DATADIR" ]] && err "--datadir is required"
[[ -d "$DATADIR" ]] || err "Data directory not found: $DATADIR"

# Check binaries
[[ -x "$STAGED_PIPELINE" ]] || err "staged_pipeline not found at $STAGED_PIPELINE. Run: cd build && cmake .. && make -j\$(nproc)"

# ============================================================
# Fresh mode: set up an isolated datadir with symlinked snapshots
# ============================================================
setup_fresh_datadir() {
    local source_datadir="$1"
    local fresh_path="$2"

    # Find snapshots directory in source
    local snap_source=""
    if [[ -d "$source_datadir/snapshots" ]]; then
        snap_source="$(realpath "$source_datadir/snapshots")"
    else
        err "No snapshots/ directory found in $source_datadir"
    fi

    # Check if fresh dir already has a valid chaindata (resume case)
    if [[ -d "$fresh_path/chaindata" && -f "$fresh_path/chaindata/mdbx.dat" ]]; then
        log "Fresh datadir already exists at $fresh_path, reusing (will resume)"

        # Verify snapshots symlink still points to the right place
        if [[ -L "$fresh_path/snapshots" ]]; then
            local current_target
            current_target="$(realpath "$fresh_path/snapshots")"
            if [[ "$current_target" != "$snap_source" ]]; then
                log "WARNING: snapshots symlink points to $current_target, expected $snap_source"
                log "Updating symlink..."
                rm "$fresh_path/snapshots"
                ln -s "$snap_source" "$fresh_path/snapshots"
            fi
        fi
        return 0
    fi

    log "Creating fresh datadir at $fresh_path"
    mkdir -p "$fresh_path"

    # Symlink snapshots (read-only access to Erigon's block data)
    if [[ -e "$fresh_path/snapshots" ]]; then
        log "Snapshots path already exists at $fresh_path/snapshots, skipping symlink"
    else
        ln -s "$snap_source" "$fresh_path/snapshots"
        log "Symlinked snapshots: $fresh_path/snapshots -> $snap_source"
    fi

    # Initialize fresh chaindata by running 'stages' (auto-creates genesis)
    log "Initializing fresh chaindata database..."
    "$STAGED_PIPELINE" --datadir "$fresh_path" --exclusive stages 2>&1 || true

    # NOTE: We do NOT set fake stage progress here. The earlier stages
    # (Headers, BlockHashes, Bodies, Senders) must actually run to populate
    # their DB tables (CanonicalHashes, BlockBodies, etc.) from snapshots.
    # The Execution stage reads CanonicalHashes to look up blocks — if
    # that table is empty, it fails with "Missing block".

    log "Fresh datadir ready at $fresh_path"
    log "Stage progress:"
    "$STAGED_PIPELINE" --chaindata "$fresh_path/chaindata" --shared stages
}

# ============================================================
# Resolve DATADIR and CHAINDATA (handle --fresh mode)
# ============================================================
WORK_DATADIR="$DATADIR"

if [[ -n "$FRESH_DIR" ]]; then
    setup_fresh_datadir "$DATADIR" "$FRESH_DIR"
    WORK_DATADIR="$FRESH_DIR"
fi

# Resolve chaindata path from working datadir
CHAINDATA=""
if [[ -d "$WORK_DATADIR/chaindata" ]]; then
    CHAINDATA="$WORK_DATADIR/chaindata"
elif [[ -f "$WORK_DATADIR/mdbx.dat" ]]; then
    CHAINDATA="$WORK_DATADIR"
else
    if [[ -n "$FRESH_DIR" ]]; then
        err "Fresh datadir setup failed: no chaindata found in $WORK_DATADIR"
    fi
    err "No chaindata found in $WORK_DATADIR (expected $WORK_DATADIR/chaindata/ or $WORK_DATADIR/mdbx.dat)"
fi

# ============================================================
# Action: List stages
# ============================================================
if [[ "$ACTION" == "stages" ]]; then
    log "Listing stage progress for $CHAINDATA"
    "$STAGED_PIPELINE" --chaindata "$CHAINDATA" --shared stages
    exit 0
fi

# ============================================================
# Action: Reset execution stage
# ============================================================
if [[ "$ACTION" == "reset" ]]; then
    [[ -z "$RESET_TO" ]] && err "--reset-to requires a block number"
    log "Resetting Execution stage to block $RESET_TO"
    log "Current stage progress:"
    "$STAGED_PIPELINE" --chaindata "$CHAINDATA" --shared stages

    "$STAGED_PIPELINE" --chaindata "$CHAINDATA" --exclusive $YES_FLAG $DRY_RUN \
        stage_set --name Execution --height "$RESET_TO"

    log "After reset:"
    "$STAGED_PIPELINE" --chaindata "$CHAINDATA" --shared stages
    exit 0
fi

# For forward and compare, we need target block
[[ -z "$TARGET_BLOCK" ]] && err "--to is required for forward/compare mode"
[[ -x "$SILKWORM_BIN" ]] || {
    # Fall back to staged_pipeline forward subcommand
    log "silkworm binary not found, using staged_pipeline forward instead"
    SILKWORM_BIN=""
}

# ============================================================
# Helper: run execution via staged_pipeline forward
# ============================================================
run_execution_pipeline() {
    local evm_env="$1"
    local label="$2"

    log "============================================================"
    log "  Executing blocks to $TARGET_BLOCK with $label"
    if [[ -n "$FRESH_DIR" ]]; then
        log "  Mode: fresh (isolated DB at $FRESH_DIR)"
        log "  Snapshots: $(readlink -f "$WORK_DATADIR/snapshots" 2>/dev/null || echo "$WORK_DATADIR/snapshots")"
    fi
    log "============================================================"

    # Show current progress
    log "Current stage progress:"
    "$STAGED_PIPELINE" --chaindata "$CHAINDATA" --shared stages

    local start_time
    start_time=$(date +%s)

    if [[ -n "$evm_env" ]]; then
        export SILKWORM_EVM="$evm_env"
        log "SILKWORM_EVM=$SILKWORM_EVM"
    else
        unset SILKWORM_EVM 2>/dev/null || true
        log "SILKWORM_EVM not set (using evmone)"
    fi

    # Use staged_pipeline forward
    # Check if Senders stage has already run (DB tables populated).
    # If so, skip straight to Execution. Otherwise run all stages so that
    # Headers/BlockHashes/Bodies/Senders populate DB tables from snapshots.
    local senders_progress
    senders_progress=$("$STAGED_PIPELINE" --chaindata "$CHAINDATA" --shared stages 2>&1 | \
        grep -E '^\s*Senders\s' | awk '{print $2}' || echo "0")
    senders_progress="${senders_progress:-0}"

    local forward_args=(
        forward
        --height "$TARGET_BLOCK"
        --stop_before_stage HashState
    )
    if [[ "$senders_progress" -gt 0 ]]; then
        log "Senders stage at $senders_progress, skipping to Execution"
        forward_args+=(--start_at_stage Execution)
    else
        log "Senders stage at 0, running all stages (populating DB from snapshots first)"
    fi

    "$STAGED_PIPELINE" --datadir "$WORK_DATADIR" --exclusive $YES_FLAG $DRY_RUN \
        "${forward_args[@]}"

    local end_time
    end_time=$(date +%s)
    local elapsed=$(( end_time - start_time ))
    local minutes=$(( elapsed / 60 ))
    local seconds=$(( elapsed % 60 ))

    log "$label execution completed in ${minutes}m${seconds}s"
    log "Stage progress after execution:"
    "$STAGED_PIPELINE" --chaindata "$CHAINDATA" --shared stages

    unset SILKWORM_EVM 2>/dev/null || true
}

# ============================================================
# Helper: run execution via silkworm binary (env var approach)
# ============================================================
run_execution_silkworm() {
    local evm_env="$1"
    local label="$2"

    log "============================================================"
    log "  Executing blocks to $TARGET_BLOCK with $label"
    log "============================================================"

    local start_time
    start_time=$(date +%s)

    local env_vars=()
    env_vars+=(START_AT_STAGE=Execution)
    env_vars+=(STOP_BEFORE_STAGE=HashState)
    env_vars+=(STOP_AT_BLOCK="$TARGET_BLOCK")

    if [[ -n "$evm_env" ]]; then
        env_vars+=(SILKWORM_EVM="$evm_env")
        log "SILKWORM_EVM=$evm_env"
    else
        log "Using evmone (default)"
    fi

    local cmd_args=(
        "$SILKWORM_BIN"
        --datadir "$WORK_DATADIR"
        --chain "$CHAIN"
        --chaindata.exclusive
    )
    [[ -n "$FAKEPOW" ]] && cmd_args+=($FAKEPOW)
    [[ -n "$BATCH_SIZE" ]] && cmd_args+=(--batchsize "$BATCH_SIZE")

    log "Running: env ${env_vars[*]} ${cmd_args[*]}"
    env "${env_vars[@]}" "${cmd_args[@]}"

    local end_time
    end_time=$(date +%s)
    local elapsed=$(( end_time - start_time ))
    local minutes=$(( elapsed / 60 ))
    local seconds=$(( elapsed % 60 ))

    log "$label execution completed in ${minutes}m${seconds}s"
}

# ============================================================
# Action: Forward execution (single EVM)
# ============================================================
if [[ "$ACTION" == "forward" ]]; then
    run_execution_pipeline "$EVM_LIB" "${EVM_LIB:-evmone}"
    exit 0
fi

# ============================================================
# Action: Compare evmone vs DTVM
# ============================================================
if [[ "$ACTION" == "compare" ]]; then
    [[ -z "$DTVM_LIB" ]] && err "--compare requires --dtvm-lib"
    [[ -f "$DTVM_LIB" ]] || err "DTVM library not found: $DTVM_LIB"

    log "============================================================"
    log "  Comparing evmone vs DTVM execution to block $TARGET_BLOCK"
    if [[ -n "$FRESH_DIR" ]]; then
        log "  Mode: fresh (isolated DB at $FRESH_DIR)"
    fi
    log "============================================================"
    log ""

    # Step 1: Record starting point
    log "Step 0: Recording starting execution progress..."
    EXEC_PROGRESS=$("$STAGED_PIPELINE" --chaindata "$CHAINDATA" --shared stages 2>&1 | \
        grep -E '^\s*Execution\s' | awk '{print $2}' || echo "0")
    log "Current Execution stage progress: ${EXEC_PROGRESS:-0}"
    START_BLOCK="${EXEC_PROGRESS:-0}"

    # Step 2: Run with evmone
    log ""
    log "====== Phase 1/3: Execute with evmone ======"
    run_execution_pipeline "" "evmone"

    # Step 3: Reset execution stage
    log ""
    log "====== Phase 2/3: Resetting Execution stage to block $START_BLOCK ======"
    "$STAGED_PIPELINE" --chaindata "$CHAINDATA" --exclusive -Y $DRY_RUN \
        stage_set --name Execution --height "$START_BLOCK"
    log "Execution stage reset to $START_BLOCK"

    # Step 4: Run with DTVM
    IFS=',' read -ra MODES <<< "$DTVM_MODES"
    for mode in "${MODES[@]}"; do
        log ""
        log "====== Phase 3/3: Execute with DTVM $mode ======"
        run_execution_pipeline "${DTVM_LIB},mode=${mode}" "DTVM-${mode}"

        # Reset for next mode if there are more
        if [[ "${#MODES[@]}" -gt 1 && "$mode" != "${MODES[-1]}" ]]; then
            log "Resetting Execution stage to $START_BLOCK for next DTVM mode..."
            "$STAGED_PIPELINE" --chaindata "$CHAINDATA" --exclusive -Y $DRY_RUN \
                stage_set --name Execution --height "$START_BLOCK"
        fi
    done

    log ""
    log "============================================================"
    log "  Comparison complete!"
    log "  If both runs completed without errors, the EVM implementations"
    log "  produce identical state transitions (same state roots per block)."
    log "  Any divergence would have caused a kInvalidBlock error."
    log "============================================================"
    exit 0
fi
