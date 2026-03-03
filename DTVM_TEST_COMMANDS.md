# Running Silkworm Tests with DTVM

All commands should be run from the silkworm root directory.

## Environment Variables

- `SILKWORM_EVM` -- Path to the EVMC-compliant VM shared library. Options (like mode) are appended after a comma.
- `LD_LIBRARY_PATH` -- Must include the directory containing libdtvmapi.so for dynamic linker resolution.

Without `SILKWORM_EVM` set, silkworm uses evmone (the default VM).

## Unit Tests (silkworm_core_test)

### With DTVM multipass mode

```bash
SILKWORM_EVM="/home/admin/cl507523/antchain/DTVM_github/build/lib/libdtvmapi.so,mode=multipass" \
LD_LIBRARY_PATH=/home/admin/cl507523/antchain/DTVM_github/build/lib:$LD_LIBRARY_PATH \
./build/silkworm/core/silkworm_core_test
```

### With DTVM interpreter mode

```bash
SILKWORM_EVM="/home/admin/cl507523/antchain/DTVM_github/build/lib/libdtvmapi.so,mode=interpreter" \
LD_LIBRARY_PATH=/home/admin/cl507523/antchain/DTVM_github/build/lib:$LD_LIBRARY_PATH \
./build/silkworm/core/silkworm_core_test
```

## Ethereum EL Tests (ethereum)

### With DTVM multipass mode

```bash
SILKWORM_EVM="/home/admin/cl507523/antchain/DTVM_github/build/lib/libdtvmapi.so,mode=multipass" \
LD_LIBRARY_PATH=/home/admin/cl507523/antchain/DTVM_github/build/lib:$LD_LIBRARY_PATH \
./build/cmd/test/ethereum --threads 1
```

### With DTVM interpreter mode

```bash
SILKWORM_EVM="/home/admin/cl507523/antchain/DTVM_github/build/lib/libdtvmapi.so,mode=interpreter" \
LD_LIBRARY_PATH=/home/admin/cl507523/antchain/DTVM_github/build/lib:$LD_LIBRARY_PATH \
./build/cmd/test/ethereum --threads 1
```

## Baseline (evmone, for comparison)

```bash
./build/silkworm/core/silkworm_core_test
./build/cmd/test/ethereum --threads 4
```

## Build

```bash
cd /home/admin/cl507523/antchain/silkworm
mkdir -p build && cd build
cmake .. -DCMAKE_POLICY_VERSION_MINIMUM=3.5
make -j$(nproc) silkworm_core_test ethereum
```
