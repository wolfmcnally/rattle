# Hosted `wasm32` Compiler Sources

This directory contains the target-specific hosted compiler modules and staging contract for building `rattle.wasm` directly from this repository without external `.patch` files.

## Contents

- `manifest.json` — declarative list of the 59 canonical crate roots in `rattle/`, native-only `.rt` files omitted from the single-threaded Wasm host, and hosted overlay `.rt` files under this directory.
- `stage.py` — standalone staging script that assembles all 61 crates (including `logic_hashes` and the non-self-referential `compiler_source/lib.rt` source-identity stamp plus `rattle/proofs.list` and `rattle/specs.list` from `rattle/library/core/`).
- Plain `.rt` hosted modules (`antt/`, `cli/`, `codegen/`, `core/num/bits.rt`, `driver/`, `files/`, `interpreter/`, `known_logic/`, `logic_hashes/`, `pool/`, `rattle/`, `runtime/`).

## Contract Boundary With Native `cli/rattle`

Canonical `rattle/compiler/cli/rattle/src/wasm*.rt` carries `#[never_panics]` annotations checked by native `proofs.rt` and calls the `wasm32` entry points on canonical `layout`. The hosted `rattle/wasm*.rt` overlays in this directory extend emission for browser, WASI, and scoped targets using the same canonical `layout` without weakening native `#[never_panics]` contracts. Both paths remain temporarily separated until the unified Wasm backend (`compiler/backend/wasm/`) replaces them.

## Standalone Build

Stage a clean tree from `HEAD` (or pass `--working-tree` during local iteration):

```sh
python3 -IB rattle/compiler/wasm_host/stage.py --fork . --out /tmp/wasm-host-tree
```

Build `rattle.wasm` with an existing Wasm host and seed compiler, then validate the output:

```sh
mkdir -p /tmp/wasm-host-out
rattle-host --dir /tmp/wasm-host-tree::tree --rw-dir /tmp/wasm-host-out::out seed-rattle.wasm --self
wasm-tools validate /tmp/wasm-host-out/rattle.wasm
```

Default `x86_64-linux` Bazel and bootstrap targets do not read this directory.
