#!/usr/bin/env python3
"""
Run a selected block range from tests/real_blocks with evmone/DTVM modes.

Examples:
  python3 scripts/run_real_blocks_range.py --from 21440600 --to 21440700
  python3 scripts/run_real_blocks_range.py --from 21440600 --to 21440700 \
      --engine dtvm --dtvm-modes interpreter,multipass
"""

import argparse
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path


RANGE_FILE_RE = re.compile(r"^real_block_(\d+)(?:-(\d+))?\.json$")


def parse_num(value: str) -> int:
    return int(value, 16) if value.startswith("0x") else int(value)


def parse_dtvm_modes(raw: str) -> list[str]:
    modes = [x.strip() for x in raw.split(",") if x.strip()]
    if not modes:
        raise ValueError("No DTVM mode provided")
    allowed = {"interpreter", "multipass"}
    invalid = [m for m in modes if m not in allowed]
    if invalid:
        raise ValueError(f"Unsupported DTVM mode(s): {', '.join(invalid)}")
    return modes


def list_matching_files(source_dir: Path, start: int, end: int, match_mode: str) -> list[Path]:
    matched: list[Path] = []
    for path in sorted(source_dir.glob("real_block_*.json")):
        m = RANGE_FILE_RE.match(path.name)
        if not m:
            continue
        a = int(m.group(1))
        b = int(m.group(2) or m.group(1))

        if match_mode == "overlap":
            ok = not (b < start or a > end)
        else:  # contained
            ok = (a >= start and b <= end)
        if ok:
            matched.append(path)
    return matched


def stage_files(files: list[Path], stage_root: Path) -> Path:
    blockchain_dir = stage_root / "BlockchainTests"
    if blockchain_dir.exists():
        shutil.rmtree(blockchain_dir)
    blockchain_dir.mkdir(parents=True, exist_ok=True)

    for src in files:
        dst = blockchain_dir / src.name
        try:
            os.symlink(src.resolve(), dst)
        except OSError:
            shutil.copy2(src, dst)
    return stage_root


def run_cmd(cmd: list[str]) -> int:
    print(f"\n$ {' '.join(cmd)}")
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    assert p.stdout is not None
    for line in p.stdout:
        print(line, end="")
    return p.wait()


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Run selected block-range test files from tests/real_blocks"
    )
    parser.add_argument("--from", dest="from_block", required=True,
                        help="Start block number (decimal or hex, e.g. 21440600 or 0x14725c8)")
    parser.add_argument("--to", dest="to_block", required=True,
                        help="End block number (decimal or hex)")
    parser.add_argument("--source", default="tests/real_blocks/BlockchainTests",
                        help="Source directory containing real_block_*.json files")
    parser.add_argument("--stage-root", default=None,
                        help="Staging tests root (contains BlockchainTests). "
                             "Default: tests/range_runs/<from>_<to>")
    parser.add_argument("--match-mode", choices=["overlap", "contained"], default="overlap",
                        help="File match strategy: overlap (default) or fully contained")
    parser.add_argument("--engine", choices=["evmone", "dtvm", "both"], default="both",
                        help="Which engine to run")
    parser.add_argument("--dtvm-modes", default="interpreter,multipass",
                        help="Comma-separated DTVM modes (interpreter,multipass)")
    parser.add_argument("--dtvm-lib", default="./libdtvmapi.so",
                        help="DTVM EVMC library path")
    parser.add_argument("--ethereum-bin", default="./build/cmd/test/ethereum",
                        help="Ethereum test runner binary")
    parser.add_argument("--threads", type=int, default=1, help="Runner thread count")
    parser.add_argument("--dry-run", action="store_true", help="Only list selected files")
    args = parser.parse_args()

    start = parse_num(args.from_block)
    end = parse_num(args.to_block)
    if start > end:
        print(f"Error: start block {start} > end block {end}")
        return 1

    source_dir = Path(args.source)
    if not source_dir.exists():
        print(f"Error: source directory not found: {source_dir}")
        return 1

    matches = list_matching_files(source_dir, start, end, args.match_mode)
    print(f"Selected {len(matches)} file(s) from {source_dir} for range [{start}, {end}]")
    if matches:
        for p in matches[:10]:
            print(f"  - {p.name}")
        if len(matches) > 10:
            print(f"  ... and {len(matches) - 10} more")
    else:
        print("No matching files found.")
        return 2

    if args.dry_run:
        return 0

    stage_root = Path(args.stage_root) if args.stage_root else Path(f"tests/range_runs/{start}_{end}")
    tests_root = stage_files(matches, stage_root)
    print(f"Staged files under: {tests_root / 'BlockchainTests'}")

    ethereum_bin = str(Path(args.ethereum_bin))
    if not Path(ethereum_bin).exists():
        print(f"Error: ethereum runner not found: {ethereum_bin}")
        return 1

    results: list[tuple[str, int]] = []

    if args.engine in ("evmone", "both"):
        rc = run_cmd([
            ethereum_bin,
            "--tests", str(tests_root),
            "--threads", str(args.threads),
        ])
        results.append(("evmone", rc))

    if args.engine in ("dtvm", "both"):
        try:
            modes = parse_dtvm_modes(args.dtvm_modes)
        except ValueError as e:
            print(f"Error: {e}")
            return 1
        for mode in modes:
            evm_arg = f"{args.dtvm_lib},mode={mode}"
            rc = run_cmd([
                ethereum_bin,
                "--evm", evm_arg,
                "--tests", str(tests_root),
                "--threads", str(args.threads),
            ])
            results.append((f"dtvm:{mode}", rc))

    print("\n=== Summary ===")
    all_ok = True
    for name, rc in results:
        status = "PASS" if rc == 0 else "FAIL"
        print(f"{name:16s} {status} (rc={rc})")
        if rc != 0:
            all_ok = False
    return 0 if all_ok else 1


if __name__ == "__main__":
    sys.exit(main())
