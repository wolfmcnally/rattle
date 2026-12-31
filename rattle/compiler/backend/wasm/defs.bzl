# SPDX-License-Identifier: Apache-2.0

"""Build Wasm backend subcrates with target-appropriate std and logic selections."""

load("//bazel:rules.bzl", "rattle_library")

_WASM_DEPS = {
    "//library/std": "//bazel:std",
    "//compiler/backend/codegen": "//compiler/backend/codegen/wasm:codegen",
}

def wasm_library(name, deps, native_logic = "//compiler:wasm_native_logic", **kwargs):
    # Keep the native dependency lists explicit for bootstrap/steps.sh.
    rattle_library(
        name = name,
        deps = select({
            "//compiler:wasm32": [_WASM_DEPS.get(dep, dep) for dep in deps],
            "//conditions:default": deps,
        }),
        logic = select({
            "//compiler:wasm32": "//compiler:wasm_logic",
            "//conditions:default": native_logic,
        }),
        **kwargs
    )
