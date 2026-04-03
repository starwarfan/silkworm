#!/usr/bin/env python3
"""
fetch_test_clean.py

流水线脚本：分批 fetch 区块 → 用 DTVM interpreter + multipass 测试 → 删除测试文件。
每批处理完再 fetch 下一批，节省磁盘空间。

Usage:
    # 基本用法：fetch 区块 21460000-21460100，每批 10 个区块
    python3 scripts/fetch_test_clean.py \
        --rpc https://api.zan.top/node/v1/eth/mainnet/<key> \
        --from 21460000 --to 21460100 --batch 10

    # 使用 latest-N 语法
    python3 scripts/fetch_test_clean.py \
        --rpc https://api.zan.top/node/v1/eth/mainnet/<key> \
        --from latest-100 --to latest --batch 20

    # 自定义选项
    python3 scripts/fetch_test_clean.py \
        --rpc https://api.zan.top/node/v1/eth/mainnet/<key> \
        --from 21460000 --to 21460100 --batch 10 \
        --keep-on-fail          # 测试失败时保留文件不删
        --dtvm-modes interpreter,multipass  # 指定 DTVM 模式

Dependencies:
    pip install rlp
"""

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.request


def resolve_block_number(rpc_url, spec):
    """Resolve 'latest', 'latest-N', hex, or plain integer to a block number."""
    if spec.startswith("latest"):
        req_data = json.dumps({"jsonrpc": "2.0", "method": "eth_blockNumber", "params": [], "id": 1}).encode()
        req = urllib.request.Request(rpc_url, data=req_data, headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=15) as resp:
            latest = int(json.loads(resp.read().decode())["result"], 16)
        if spec == "latest":
            return latest
        offset = int(spec.split("-", 1)[1])
        return latest - offset
    return int(spec, 16) if spec.startswith("0x") else int(spec)


def run_cmd(args, timeout=600, stream=False):
    """Run a command, return (returncode, stdout+stderr)."""
    try:
        if stream:
            proc = subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                    text=True, bufsize=1)
            lines = []
            for line in proc.stdout:
                print(f"    {line}", end="", flush=True)
                lines.append(line)
            proc.wait(timeout=timeout)
            return proc.returncode, "".join(lines)
        else:
            r = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
            return r.returncode, r.stdout + r.stderr
    except subprocess.TimeoutExpired:
        if stream:
            proc.kill()
        return -1, "TIMEOUT"


def fetch_batch(rpc_url, block_start, block_end, outdir, delay):
    """Fetch a batch of blocks, return list of generated file paths."""
    script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fetch_rpc_block_test.py")
    generated = []
    failed = []

    for bn in range(block_start, block_end + 1):
        filename = f"real_block_{bn}.json"
        filepath = os.path.join(outdir, filename)

        print(f"  Fetching block {bn} ...", flush=True)
        cmd = [
            sys.executable, "-u", script,
            "--rpc", rpc_url,
            "--block", str(bn),
            "--out", filepath,
        ]
        # fetch_rpc_block_test.py only supports --rpc, --block, --out (no --network / fetch mode flags)

        rc, output = run_cmd(cmd, timeout=600, stream=True)
        if rc == 0 and os.path.exists(filepath):
            size_kb = os.path.getsize(filepath) / 1024
            print(f"  Block {bn}: OK ({size_kb:.0f} KB)")
            generated.append(filepath)
        else:
            print(f"  Block {bn}: FAILED (rc={rc})")
            if output.strip():
                for line in output.strip().split("\n")[-3:]:
                    print(f"    {line}")
            failed.append(bn)

        if bn < block_end:
            time.sleep(delay)

    return generated, failed


def run_dtvm_test(ethereum_bin, tests_root, dtvm_lib, mode):
    """Run ethereum test with a DTVM mode, return (ok, output)."""
    evm_arg = f"{dtvm_lib},mode={mode}"
    cmd = [ethereum_bin, "--evm", evm_arg, "--tests", tests_root, "--threads", "1"]
    print(f"  Running DTVM {mode} ...", flush=True)
    rc, output = run_cmd(cmd, timeout=1200, stream=False)
    return rc == 0, output


def main():
    parser = argparse.ArgumentParser(
        description="流水线: fetch 区块 → DTVM interpreter+multipass 测试 → 清理文件")
    parser.add_argument("--rpc", required=True, help="Ethereum RPC URL")
    parser.add_argument("--from", dest="from_block", required=True,
                        help="起始区块 (数字, hex, 或 'latest-N')")
    parser.add_argument("--to", dest="to_block", required=True,
                        help="结束区块 (数字, hex, 或 'latest')")
    parser.add_argument("--batch", type=int, default=10,
                        help="每批处理的区块数 (default: 10)")
    parser.add_argument("--dtvm-lib", default="./libdtvmapi.so",
                        help="DTVM library 路径 (default: ./libdtvmapi.so)")
    parser.add_argument("--dtvm-modes", default="interpreter,multipass",
                        help="DTVM 测试模式，逗号分隔 (default: interpreter,multipass)")
    parser.add_argument("--ethereum-bin", default="./build/cmd/test/ethereum",
                        help="ethereum 测试二进制路径")
    parser.add_argument("--delay", type=float, default=3.0,
                        help="区块 fetch 间隔秒数 (default: 3)")
    parser.add_argument("--keep-on-fail", action="store_true",
                        help="测试失败时保留文件不删除")
    parser.add_argument("--log", default=None,
                        help="结果日志文件路径 (default: fetch_test_clean.log)")
    args = parser.parse_args()

    start = resolve_block_number(args.rpc, args.from_block)
    end = resolve_block_number(args.rpc, args.to_block)
    dtvm_modes = [m.strip() for m in args.dtvm_modes.split(",")]
    log_path = args.log or "fetch_test_clean.log"

    if start < 0:
        print(f"Error: resolved start block {start} is negative (chain tip too low for 'latest-N').")
        sys.exit(1)

    if start > end:
        print(f"Error: start block {start} > end block {end}")
        sys.exit(1)

    # Check ethereum binary exists
    if not os.path.isfile(args.ethereum_bin):
        print(f"Error: ethereum binary not found: {args.ethereum_bin}")
        sys.exit(1)

    # Build batch ranges
    batches = []
    bn = start
    while bn <= end:
        batch_end = min(bn + args.batch - 1, end)
        batches.append((bn, batch_end))
        bn = batch_end + 1

    total_blocks = end - start + 1
    total_batches = len(batches)

    print(f"{'='*60}")
    print(f"  Fetch → Test → Clean Pipeline")
    print(f"{'='*60}")
    print(f"  Blocks:     {start} to {end} ({total_blocks} blocks)")
    print(f"  Batches:    {total_batches} (batch size: {args.batch})")
    print(f"  DTVM modes: {', '.join(dtvm_modes)}")
    print(f"  Keep fails: {args.keep_on_fail}")
    print(f"  Log:        {log_path}")
    print(f"{'='*60}")
    print()

    # Overall stats
    stats = {
        "total_blocks": total_blocks,
        "fetched": 0,
        "fetch_failed": 0,
        "test_passed": {m: 0 for m in dtvm_modes},
        "test_failed": {m: 0 for m in dtvm_modes},
        "cleaned": 0,
        "kept": 0,
        "failed_blocks": [],
        "test_fail_batches": {m: [] for m in dtvm_modes},
    }

    start_time = time.time()

    for batch_idx, (batch_start, batch_end) in enumerate(batches):
        batch_label = f"{batch_start}-{batch_end}"
        batch_size = batch_end - batch_start + 1
        print(f"\n{'='*60}")
        print(f"  Batch {batch_idx+1}/{total_batches}: blocks {batch_label} ({batch_size} blocks)")
        print(f"{'='*60}")

        # Create a temporary test directory for this batch
        # Structure: tmpdir/BlockchainTests/*.json
        tmpdir = tempfile.mkdtemp(prefix=f"batch_{batch_start}_{batch_end}_")
        bc_dir = os.path.join(tmpdir, "BlockchainTests")
        os.makedirs(bc_dir)

        # Step 1: Fetch
        print(f"\n[1/3] Fetching blocks ...")
        generated, fetch_failed = fetch_batch(
            args.rpc, batch_start, batch_end, bc_dir, args.delay)

        stats["fetched"] += len(generated)
        stats["fetch_failed"] += len(fetch_failed)
        stats["failed_blocks"].extend(fetch_failed)

        if not generated:
            print(f"  No blocks fetched, skipping test & clean.")
            shutil.rmtree(tmpdir, ignore_errors=True)
            continue

        print(f"  Fetched: {len(generated)}, Failed: {len(fetch_failed)}")

        # Step 2: Test with each DTVM mode
        print(f"\n[2/3] Testing with DTVM ...")
        all_modes_passed = True

        for mode in dtvm_modes:
            ok, output = run_dtvm_test(args.ethereum_bin, tmpdir, args.dtvm_lib, mode)
            if ok:
                print(f"  DTVM {mode}: PASSED")
                stats["test_passed"][mode] += batch_size
            else:
                print(f"  DTVM {mode}: FAILED")
                # Show last few lines of output
                for line in output.strip().split("\n")[-5:]:
                    print(f"    {line}")
                stats["test_failed"][mode] += batch_size
                stats["test_fail_batches"][mode].append(batch_label)
                all_modes_passed = False

        # Step 3: Clean up
        print(f"\n[3/3] Cleaning up ...")
        if all_modes_passed or not args.keep_on_fail:
            shutil.rmtree(tmpdir, ignore_errors=True)
            stats["cleaned"] += len(generated)
            print(f"  Deleted {len(generated)} test files.")
        else:
            stats["kept"] += len(generated)
            print(f"  Kept {len(generated)} test files in: {tmpdir}")

        # Progress report
        elapsed = time.time() - start_time
        blocks_done = stats["fetched"] + stats["fetch_failed"]
        blocks_left = total_blocks - blocks_done
        if blocks_done > 0:
            avg_time = elapsed / blocks_done
            eta = avg_time * blocks_left
            eta_min = int(eta // 60)
            eta_sec = int(eta % 60)
            print(f"\n  Progress: {blocks_done}/{total_blocks} blocks, "
                  f"ETA: {eta_min}m{eta_sec}s")

    # Final summary
    elapsed = time.time() - start_time
    elapsed_min = int(elapsed // 60)
    elapsed_sec = int(elapsed % 60)

    summary_lines = [
        "",
        "=" * 60,
        "  Final Summary",
        "=" * 60,
        f"  Total blocks:    {total_blocks}",
        f"  Fetched OK:      {stats['fetched']}",
        f"  Fetch failed:    {stats['fetch_failed']}",
    ]
    for mode in dtvm_modes:
        p = stats["test_passed"][mode]
        f = stats["test_failed"][mode]
        summary_lines.append(f"  DTVM {mode}:  {p} passed, {f} failed")
    summary_lines.extend([
        f"  Files cleaned:   {stats['cleaned']}",
        f"  Files kept:      {stats['kept']}",
        f"  Time:            {elapsed_min}m{elapsed_sec}s",
    ])
    if stats["failed_blocks"]:
        summary_lines.append(f"  Failed blocks:   {stats['failed_blocks']}")
    for mode in dtvm_modes:
        if stats["test_fail_batches"][mode]:
            summary_lines.append(f"  {mode} fail batches: {stats['test_fail_batches'][mode]}")

    # All passed?
    any_fail = stats["fetch_failed"] > 0 or any(stats["test_failed"][m] > 0 for m in dtvm_modes)
    if any_fail:
        summary_lines.append("\n  RESULT: SOME FAILURES (see above)")
    else:
        summary_lines.append(f"\n  RESULT: ALL {total_blocks} BLOCKS PASSED (interpreter + multipass)")

    summary_lines.append("=" * 60)

    summary = "\n".join(summary_lines)
    print(summary)

    # Write log
    with open(log_path, "w") as f:
        f.write(summary + "\n")
    print(f"\nLog saved to {log_path}")

    sys.exit(1 if any_fail else 0)


if __name__ == "__main__":
    main()
