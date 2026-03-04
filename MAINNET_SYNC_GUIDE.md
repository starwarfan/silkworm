# Mainnet Sync Verification Guide

This document provides instructions on how to use Silkworm to sync the first 100,000 blocks (or a custom amount like 10,000 blocks for quick verification) of Ethereum Mainnet using different EVM engines: native `evmone`, `dtvm interpreter` mode, and `dtvm multipass` mode.

## Background

Silkworm allows dynamically injecting an EVMC-compatible shared library during node execution using the `SILKWORM_EVM` environment variable. By setting this environment variable appropriately, we can instruct the Silkworm node to use DTVM instead of the statically linked evmone.

## Script Usage

We have prepared a verification script at `scripts/verify_sync_mainnet.sh`. 
This script handles temporary data directory creation, environment variable injection, log monitoring, and automatically stops the node when the target block height is reached.

### 1. Verification with EVMONE
```bash
# This mode unsets SILKWORM_EVM so Silkworm uses its built-in evmone.
./scripts/verify_sync_mainnet.sh evmone
```

### 2. Verification with DTVM Interpreter
```bash
# This mode passes the DTVM library path with the interpreter mode option.
./scripts/verify_sync_mainnet.sh dtvm_interpreter
```

### 3. Verification with DTVM Multipass
```bash
# This mode passes the DTVM library path with the multipass (JIT) mode option.
./scripts/verify_sync_mainnet.sh dtvm_multipass
```

## How the script works
The script will:
1. Clear and create a new directory at `./silkworm_data/silkworm_mainnet_${MODE}`.
2. Start the `./build/cmd/silkworm` node in the background targeting `--chain mainnet`.
3. Monitor the standard output/logs.
4. Stop the node gracefully using `SIGINT` when the target block height (e.g., 10000 blocks) is detected in the synchronization log.

You can modify the `TARGET_BLOCKS` inside the script to 100000 to perform a longer verification.

## Manual Execution Example
If you want to manually run the node with DTVM in multipass mode, you can do:

```bash
export SILKWORM_EVM="../DTVM_github/build/lib/libdtvmapi.so,mode=multipass"
./build/cmd/silkworm --chain mainnet --datadir ./silkworm_data/silkworm_mainnet_dtvm_multipass
```
