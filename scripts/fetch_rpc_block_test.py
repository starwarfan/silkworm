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

def build_test_json(rpc_url, block_number_hex):
    print(f"Fetching block {block_number_hex} from {rpc_url}...")
    
    block = rpc_call(rpc_url, "eth_getBlockByNumber", [block_number_hex, True])
    if not block:
        raise Exception(f"Block {block_number_hex} not found")
        
    print(f"Block contains {len(block['transactions'])} transactions")
    
    # 1. Fetch prestate traces
    print("Fetching prestate traces (this requires archive node + prestateTracer)...")
    traces = rpc_call(rpc_url, "debug_traceBlockByNumber", [block_number_hex, {"tracer": "prestateTracer"}])
    
    merged_prestate = {}
    for tx_trace in traces:
        if 'result' in tx_trace and tx_trace['result']:
            for addr, state in tx_trace['result'].items():
                if addr not in merged_prestate:
                    merged_prestate[addr] = state

    pre_state = {}
    for addr, state in merged_prestate.items():
        pre_state[addr] = {
            "balance": state.get("balance", "0x0"),
            "nonce": state.get("nonce", "0x0"),
            "code": state.get("code", "0x"),
            "storage": state.get("storage", {})
        }
        
    print(f"Total accounts in pre-state: {len(pre_state)}")

    # 2. Fetch raw blocks for RLP
    print("Fetching raw blocks for RLP generation...")
    prev_block_hex = hex(int(block_number_hex, 16) - 1)
    raw_genesis_block = rpc_call(rpc_url, "debug_getRawBlock", [prev_block_hex])
    raw_test_block = rpc_call(rpc_url, "debug_getRawBlock", [block_number_hex])
    
    # In some custom chains, tx lists in raw RLP aren't properly wrapped as typed txs
    # We parse and re-wrap them for Silkworm's decoder
    
    # For genesis block in tests, it's safer to provide an empty block (no txs, no ommers)
    # but with the correct header, so we patch it:
    decoded_genesis = rlp.decode(bytes.fromhex(raw_genesis_block[2:]))
    empty_genesis_rlp = "0x" + rlp.encode([decoded_genesis[0], [], []]).hex()
    
    fixed_test_block_rlp = fix_block_rlp(raw_test_block)

    test_name = f"RealBlock_{int(block_number_hex, 16)}"
    
    # Build the JSON structure matching ethereum-tests/BlockchainTests
    test_json = {
        test_name: {
            "network": "Shanghai", # Default, could be customized
            "genesisRLP": empty_genesis_rlp,
            "pre": pre_state,
            "postState": {}, # Silkworm test runner will complain without it, though we ignore its check
            "blocks": [
                {
                    "rlp": fixed_test_block_rlp,
                    # We don't necessarily need "transactions" array if "rlp" is provided,
                    # but including blockHeader for clarity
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
                }
            ]
        }
    }

    # Fix integer fields just in case
    return int_to_hex(test_json)

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Fetch a real block and build a Silkworm-compatible JSON test case")
    parser.add_argument("--rpc", type=str, required=True, help="RPC Node URL")
    parser.add_argument("--block", type=str, required=True, help="Block number (hex or dec)")
    parser.add_argument("--out", type=str, default="real_block_test.json", help="Output JSON file path")
    args = parser.parse_args()
    
    if args.block.startswith("0x"):
        block_hex = args.block
    else:
        block_hex = hex(int(args.block))
        
    test_json = build_test_json(args.rpc, block_hex)
    
    with open(args.out, "w") as f:
        json.dump(test_json, f, indent=2)
        
    print(f"Test saved to {args.out}")
    print("\nNote: To run this test in Silkworm, you may need to patch cmd/test/ethereum.cpp")
    print("to ignore 'kWrongBaseFee' and 'postState' validations for custom chains.")
