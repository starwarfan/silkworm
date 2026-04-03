#!/usr/bin/env python3
"""
fetch_rpc_block_test.py

Fetches a block and its pre-state from an Ethereum RPC node (archive node with debug_traceBlockByNumber support)
and generates a JSON test fixture compatible with the ethereum-tests BlockchainTests format.
This allows running real blocks in Silkworm/DTVM using the `cmd/test/ethereum` runner.

Usage:
    python3 fetch_rpc_block_test.py --rpc <url> --block <block_number> --out <output_json>

Dependencies:
    pip install rlp
"""

import json
import urllib.request
import sys
import argparse
import rlp

def rpc_call(url, method, params):
    req_data = json.dumps({
        "jsonrpc": "2.0",
        "method": method,
        "params": params,
        "id": 1
    }).encode('utf-8')
    req = urllib.request.Request(url, data=req_data, headers={'Content-Type': 'application/json'})
    try:
        with urllib.request.urlopen(req) as response:
            res = json.loads(response.read().decode('utf-8'))
            if 'error' in res:
                raise Exception(f"RPC Error: {res['error']}")
            return res['result']
    except Exception as e:
        print(f"Failed to call {method}: {e}")
        sys.exit(1)

def int_to_hex(obj):
    """Recursively convert integers to hex strings, as expected by the test runner."""
    if isinstance(obj, dict):
        new_obj = {}
        for k, v in obj.items():
            if isinstance(v, int):
                new_obj[k] = hex(v)
            else:
                new_obj[k] = int_to_hex(v)
        return new_obj
    elif isinstance(obj, list):
        return [int_to_hex(i) for i in obj]
    else:
        return obj

def fix_block_rlp(raw_hex):
    """
    Decodes a raw block RLP and ensures typed transactions (EIP-2930, EIP-1559) 
    are properly serialized as strings (e.g. 0x02 + rlp([items])) instead of raw lists,
    which some custom chains (like Atlantic) might do incorrectly in their debug_getRawBlock output.
    """
    if raw_hex.startswith('0x'):
        raw_hex = raw_hex[2:]
    decoded = rlp.decode(bytes.fromhex(raw_hex))
    header = decoded[0]
    txs = decoded[1]
    ommers = decoded[2]
    
    fixed_txs = []
    for tx in txs:
        if isinstance(tx, list):
            if len(tx) == 12: # Type 2 (EIP-1559)
                inner_rlp = rlp.encode(tx)
                typed_tx = b'\x02' + inner_rlp
                fixed_txs.append(typed_tx)
            elif len(tx) == 11: # Type 1 (EIP-2930)
                inner_rlp = rlp.encode(tx)
                typed_tx = b'\x01' + inner_rlp
                fixed_txs.append(typed_tx)
            else:
                fixed_txs.append(tx)
        else:
            fixed_txs.append(tx)
            
    return "0x" + rlp.encode([header, fixed_txs, ommers]).hex()

def build_test_json(rpc_url, start_block_int, end_block_int):
    print(f"Fetching blocks {start_block_int} to {end_block_int} from {rpc_url}...")
    
    blocks_data = []
    for bn in range(start_block_int, end_block_int + 1):
        bn_hex = hex(bn)
        block = rpc_call(rpc_url, "eth_getBlockByNumber", [bn_hex, True])
        if not block:
            raise Exception(f"Block {bn_hex} not found")
        print(f"Block {bn} contains {len(block['transactions'])} transactions")
        blocks_data.append(block)
    
    # 1. Fetch prestate traces for all blocks in the range
    print("Fetching prestate traces (this requires archive node + prestateTracer)...")
    
    merged_prestate = {}
    for bn in range(start_block_int, end_block_int + 1):
        bn_hex = hex(bn)
        print(f"Tracing prestate for block {bn}...")
        traces = rpc_call(rpc_url, "debug_traceBlockByNumber", [bn_hex, {"tracer": "prestateTracer"}])
        
        for tx_trace in traces:
            if 'result' in tx_trace and tx_trace['result']:
                for addr, state in tx_trace['result'].items():
                    if addr not in merged_prestate:
                        # First time seeing this address, copy its full state
                        merged_prestate[addr] = {
                            "balance": state.get("balance", "0x0"),
                            "nonce": state.get("nonce", "0x0"),
                            "code": state.get("code", "0x"),
                            "storage": state.get("storage", {}).copy() if "storage" in state else {}
                        }
                    else:
                        # Address already seen, but maybe it accessed new storage keys?
                        # Since we are iterating chronologically, the first time a storage key
                        # is accessed across ALL transactions, its pre-state is the initial state
                        # at the beginning of `start_block`.
                        if "storage" in state:
                            for sk, sv in state["storage"].items():
                                if sk not in merged_prestate[addr]["storage"]:
                                    merged_prestate[addr]["storage"][sk] = sv
        
    print(f"Total accounts in pre-state: {len(merged_prestate)}")

    # 2. Fetch raw blocks for RLP
    print("Fetching raw blocks for RLP generation...")
    # Parent of block 0 is not block -1; use 0x0 (node-specific; some nodes expose genesis parent here).
    prev_block_hex = hex(start_block_int - 1) if start_block_int > 0 else "0x0"
    raw_genesis_block = rpc_call(rpc_url, "debug_getRawBlock", [prev_block_hex])
    
    decoded_genesis = rlp.decode(bytes.fromhex(raw_genesis_block[2:]))
    empty_genesis_rlp = "0x" + rlp.encode([decoded_genesis[0], [], []]).hex()
    
    test_blocks = []
    for bn in range(start_block_int, end_block_int + 1):
        bn_hex = hex(bn)
        raw_test_block = rpc_call(rpc_url, "debug_getRawBlock", [bn_hex])
        fixed_test_block_rlp = fix_block_rlp(raw_test_block)
        
        # Find corresponding block data
        block = next(b for b in blocks_data if b["number"] == bn_hex)
        
        test_blocks.append({
            "rlp": fixed_test_block_rlp,
            "blockHeader": {
                "coinbase": block["miner"],
                "difficulty": block.get("difficulty", "0x0"),
                "gasLimit": block["gasLimit"],
                "number": block["number"],
                "timestamp": block["timestamp"],
                "parentHash": block["parentHash"],
                "bloom": block.get("logsBloom", "0x0"),
                "extraData": block.get("extraData", "0x"),
                "gasUsed": block["gasUsed"],
                "receiptTrie": block.get("receiptsRoot", "0x0"),
                "stateRoot": block["stateRoot"],
                "transactionsTrie": block.get("transactionsRoot", "0x0"),
                "uncleHash": block.get("sha3Uncles", "0x0"),
                "baseFeePerGas": block.get("baseFeePerGas", "0x0"),
                "withdrawalsRoot": block.get("withdrawalsRoot", "0x0")
            }
        })

    test_name = f"RealBlocks_{start_block_int}_to_{end_block_int}"
    
    # Build the JSON structure matching ethereum-tests/BlockchainTests
    test_json = {
        test_name: {
            "network": "Shanghai", # Default, could be customized
            "genesisRLP": empty_genesis_rlp,
            "pre": merged_prestate,
            "postState": {}, # Silkworm test runner will complain without it, though we ignore its check
            "blocks": test_blocks
        }
    }

    # Fix integer fields just in case
    return int_to_hex(test_json)

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Fetch a real block (or range) and build a Silkworm-compatible JSON test case")
    parser.add_argument("--rpc", type=str, required=True, help="RPC Node URL")
    parser.add_argument("--block", type=str, required=True, help="Block number or range (e.g. 15069590 or 30000-30010)")
    parser.add_argument("--out", type=str, default="real_block_test.json", help="Output JSON file path")
    args = parser.parse_args()
    
    if "-" in args.block:
        parts = args.block.split("-")
        start_block = int(parts[0], 16) if parts[0].startswith("0x") else int(parts[0])
        end_block = int(parts[1], 16) if parts[1].startswith("0x") else int(parts[1])
    else:
        start_block = int(args.block, 16) if args.block.startswith("0x") else int(args.block)
        end_block = start_block
        
    if start_block > end_block:
        print("Error: start block must be <= end block")
        sys.exit(1)
        
    test_json = build_test_json(args.rpc, start_block, end_block)
    
    with open(args.out, "w") as f:
        json.dump(test_json, f, indent=2)
        
    print(f"Test saved to {args.out}")
    print("\nNote: To run this test in Silkworm, you may need to patch cmd/test/ethereum.cpp")
    print("to ignore 'kWrongBaseFee', 'kUnknownParent' and 'postState' validations for custom chains.")
