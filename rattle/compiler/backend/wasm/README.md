# WebAssembly 32-bit Compiler Backend

`compiler/backend/wasm` is the single WebAssembly 32-bit backend shared by both the native `rattle` binary and the self-hosted `wasm32` compiler, modeled on `compiler/backend/codegen/baseline`.

## Components

- `binary/` (`wasm_binary`): proved canonical Wasm32 binary encoder and structural validator (`push_u32`, `push_s32`, `push_s64`, `validate_and_encode`).
- `lower/` (`wasm_lower`): proved multi-function MIR-to-Wasm32 lowerer (`compile_program`) for the closed freestanding scalar, `bool`, `()`/void, and direct-call/specialization subset.
- `build/` (`wasm_build`): proved multi-unit Wasm32 specialization collector and `WasmIsBuiltFrom` theorem wrapper (`build_checked`).
- `src/` (`wasm_backend`): full Wasm32 backend crate linking `wasm_binary` for LEB128 encoding; unproved CLI builds attempt `wasm_build::build_checked` first via shared `cli/rattle/src/proved/wasm.rt::try_build_proved`, falling through to the full linear-frame emitter only for explicit unsupported-subset outcomes.

## Standalone Reproducible Self-Hosting Build Route

The self-hosted `wasm32` compiler builds directly from canonical crate sources in this repository without a separate shadow tree or file-stitcher:

1. **Crate list (`compiler/cli/rattle/wasm32/build.list`):** defines the exact 65 crates in topological build order via `--crate-name <crate>` and the hosted `--self` compilation steps.
2. **Package discovery (`library/**/BUILD.bazel`, `compiler/**/BUILD.bazel`):** each non-generated crate in `build.list` (all except generated `compiler_source`) resolves 1-to-1 unambiguously to the single package under `rattle/library/` or `rattle/compiler/` (excluding `tests`, `examples`, and `third_party`) whose `BUILD.bazel` declares `rattle_library`, `rattle_binary`, `mir_library`, or `wasm_library` with `name = "<crate>"` and contains `src/{lib,main}.rt` or `wasm32/src/{lib,main}.rt`.
3. **Canonical source projection:** for every discovered crate, copy every `<pkg>/src/**/*.rt` to `<tree>/<crate>/<rel.rt>`. Library crates (`rattle/library/*`) never apply `wasm32/src/` overlays so the hosted compiler compiles against canonical library sources.
4. **Required target adapters (`compiler/cli/rattle/wasm32/adapters.list`):** lists every required compiler `wasm32` target adapter as `<crate>/<rel.rt>` (sorted, one per line). Every entry must resolve to `<pkg>/wasm32/src/<rel.rt>` under `rattle/compiler/`, overriding `<tree>/<crate>/<rel.rt>`, and no undeclared `.rt` file may appear under a selected compiler crate's `wasm32/src/`. Copy `compiler/cli/rattle/wasm32/build.list` to `<tree>/rattle/build.list`.
5. **Deterministic source stamp (`<tree>/compiler_source/lib.rt`):** sort all staged relative paths (excluding `compiler_source/lib.rt`), compute `manifest = "".join(f"{sha256(bytes).hexdigest()}  {relpath}\n")`, let `stamp = f"wasm-{sha256(manifest).hexdigest()}"`, and write `#![dialect(Rust)]\npub const HASH: &[u8] = b"<stamp>";\n` to `<tree>/compiler_source/lib.rt`.
6. **Seed invocation and mount layout:** run `rattle-host --dir <tree>::tree --rw-dir <out>::out <seed.wasm> --self` to emit all 65 crate interfaces/codegen interfaces (130 files) plus `out/rattle.wasm` (131 products total), then repeat twice with the freshly built `rattle.wasm` as seed to verify fixed-point convergence (`gen1 == gen2`).
