# WebAssembly 32-bit Compiler Backend

`compiler/backend/wasm` is the single WebAssembly 32-bit backend shared by both the native `rattle` binary and the self-hosted `wasm32` compiler, modeled on `compiler/backend/codegen/baseline`.

## Components

- `binary/` (`wasm_binary`): proved canonical Wasm32 binary encoder and structural validator (`push_u32`, `push_s32`, `push_s64`, `validate_and_encode`).
- `linear/` (`wasm_linear_types`, `wasm_linear_statics`, `wasm_linear_ops`): proved linear-memory Wasm32 foundation crates with an acyclic dependency graph (`wasm_linear_types` → independent parallel `wasm_linear_statics` and `wasm_linear_ops`, zero dependency on `wasm_lower`) covering frame-plan validation (`FramePlanValid`), two-pass static `data`-segment planning/encoding (`PlansOrdered`, `StaticsMatch`), and linear-memory ops, tag decoding, prologue/overflow helpers, scalar ops, and place addressing (`LowersScalarOp`, `LowersPlace`).
- `lower/` (`wasm_lower`): proved multi-function MIR-to-Wasm32 lowerer (`compile_program`) for the closed freestanding scalar, `bool`, `()`/void, and direct-call/specialization subset (retained for live freestanding callers pending cutover to the unified linear lowerer).
- `build/` (`wasm_build`): proved multi-unit Wasm32 specialization collector and `WasmIsBuiltFrom` theorem wrapper (`build_checked`).
- `src/` (`wasm_backend`): full Wasm32 backend crate linking `wasm_binary` for LEB128 encoding; unproved CLI builds attempt `wasm_build::build_checked` first via shared `cli/rattle/src/proved/wasm.rt::try_build_proved`, falling through to the full linear-frame emitter only for explicit unsupported-subset outcomes.

## Linear-Memory Refinement Semantics

`compiler/backend/refinement/wasm/` establishes the modular `WasmProcessor` and `Lower/Linear*.antt` linear-memory refinement foundation:

- **Host call-stack bound and panic-vs-overflow separation:** `Semantics.antt` attaches a finite host call-stack bound premise (`WRun.bounded_stack`) over all frame-list lengths in a complete `WRun`, leaving `WState` and `WStep` unchanged. Because `Executable.antt` and `Claim.antt` quantify over `WRun`, this finite host-stack premise applies across the `WRun` domain; `Bridge.antt` uses it to drain recursive `$overflow` helper calls mapped to `PC_OVERFLOW` (`w_overflowed`) distinctly from guest panics (`w_trapped`).
- **Linear-memory `BridgeWorld`:** `Bridge.antt` maintains structural memory/stack well-formedness persistently across steps while establishing byte-level `InSync` agreement at synchronization boundaries (per shared `refinement/function/Simulation.antt`), using `Memory.initialize` for `Placed` initial memory/statics in `LinearStatics` and `Storage.read_bytes` + `Memory.number_read` (via `LinearMemory.read_le_of_encodes`) for tag decoding in `LinearRvalueStep`.
- **Current theorem and validation boundary:** `Lower/LinearModule.antt` proves conditional whole-module linear-memory refinement within the modeled semantics (`ValidModule` + `EncodesAs`) on top of the `WasmProcessor` / `functions_compose` stack. Because `model/src/Validate.antt::ValidModule` checks structural section/index invariants without full WebAssembly Core 3.0 body typing, local-declaration type agreement (`local 0 : i32`), or aggregate expanded-local count (`< 2^32`) across all encoded functions, end-to-end Core loadability and complete emitted-function coverage obligations are carried into the unified module-assembly proof when freestanding `wasm_build` and `proved/wasm.rt` cut over on top of `linear/{types,statics,ops}`.

## Standalone Reproducible Self-Hosting Build Route

The self-hosted `wasm32` compiler builds directly from canonical crate sources in this repository without a separate shadow tree or file-stitcher:

1. **Crate list (`compiler/cli/rattle/wasm32/build.list`):** defines the exact 65 crates in topological build order via `--crate-name <crate>` and the hosted `--self` compilation steps.
2. **Package discovery (`library/**/BUILD.bazel`, `compiler/**/BUILD.bazel`):** each non-generated crate in `build.list` (all except generated `compiler_source`) resolves 1-to-1 unambiguously to the single package under `rattle/library/` or `rattle/compiler/` (excluding `tests`, `examples`, and `third_party`) whose `BUILD.bazel` declares `rattle_library`, `rattle_binary`, `mir_library`, or `wasm_library` with `name = "<crate>"` and contains `src/{lib,main}.rt` or `wasm32/src/{lib,main}.rt`.
3. **Canonical source projection:** for every discovered crate, copy every `<pkg>/src/**/*.rt` to `<tree>/<crate>/<rel.rt>`. Library crates (`rattle/library/*`) never apply `wasm32/src/` overlays so the hosted compiler compiles against canonical library sources.
4. **Required target adapters (`compiler/cli/rattle/wasm32/adapters.list`):** lists every required compiler `wasm32` target adapter as `<crate>/<rel.rt>` (sorted, one per line). Every entry must resolve to `<pkg>/wasm32/src/<rel.rt>` under `rattle/compiler/`, overriding `<tree>/<crate>/<rel.rt>`, and no undeclared `.rt` file may appear under a selected compiler crate's `wasm32/src/`. Copy `compiler/cli/rattle/wasm32/build.list` to `<tree>/rattle/build.list`.
5. **Deterministic source stamp (`<tree>/compiler_source/lib.rt`):** sort all staged relative paths (excluding `compiler_source/lib.rt`), compute `manifest = "".join(f"{sha256(bytes).hexdigest()}  {relpath}\n")`, let `stamp = f"wasm-{sha256(manifest).hexdigest()}"`, and write `#![dialect(Rust)]\npub const HASH: &[u8] = b"<stamp>";\n` to `<tree>/compiler_source/lib.rt`.
6. **Seed invocation and mount layout:** run `rattle-host --dir <tree>::tree --rw-dir <out>::out <seed.wasm> --self` to emit all 65 crate interfaces/codegen interfaces (130 files) plus `out/rattle.wasm` (131 products total), then repeat twice with the freshly built `rattle.wasm` as seed to verify fixed-point convergence (`gen1 == gen2`).
