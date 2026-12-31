# WebAssembly 32-bit Compiler Backend

`compiler/backend/wasm` is the single WebAssembly 32-bit backend shared by both the native `rattle` binary and the self-hosted `wasm32` compiler, modeled on `compiler/backend/codegen/baseline`.

## Components

- `binary/` (`wasm_binary`): proved canonical Wasm32 binary encoder and structural validator (`push_u32`, `push_s32`, `push_s64`, `validate_and_encode`).
- `lower/` (`wasm_lower`): proved MIR-to-Wasm32 lowerer (`compile_function`) for the closed freestanding scalar subset.
- `build/` (`wasm_build`): proved multi-unit Wasm32 MIR lowering theorem wrapper.
- `src/` (`wasm_backend`): full Wasm32 backend crate linking `wasm_binary` and `wasm_lower`. All LEB128 encoding delegates to `wasm_binary`, closed freestanding `Target::Browser` programs attempt `wasm_lower::compile_function` first, and unsupported constructs fall through to the full linear-frame emitter covering browser exports, WASI commands, hosted compiler builds, shared slices, named private calls, and scoped joins.

## Self-Hosting Build Graph

The self-hosted `wasm32` compiler builds directly from canonical crate sources declared in `rattle/library/**/BUILD.bazel` and `rattle/compiler/**/BUILD.bazel`, using the topological crate graph in `compiler/cli/rattle/wasm32/build.list` and per-crate `wasm32/src/` target adapters under `compiler/`:

- Compiler crates that require a `wasm32`-specific host adapter keep only their narrow target files in `<crate>/wasm32/src/` (`antt`, `codegen`, `runtime`, `cli`, `cli/rattle`, `files`, `pool`, `known-logic`, `logic-hashes`).
- Staging copies each crate's `src/**/*.rt` from `build.list`, overlays compiler `<crate>/wasm32/src/**/*.rt`, copies `compiler/cli/rattle/wasm32/build.list` to `rattle/build.list`, and emits the non-self-referential `compiler_source/lib.rt` stamp.
- Invoking `rattle-host --dir <tree>::tree --rw-dir <out>::out <seed.wasm> --self` compiles all 64 crates in `build.list` order and emits `out/rattle.wasm`.
