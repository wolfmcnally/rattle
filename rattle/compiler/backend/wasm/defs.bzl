# SPDX-License-Identifier: Apache-2.0

"""Build Wasm backend subcrates with target-appropriate std and logic selections."""

load("//bazel:rules.bzl", "rattle_library")

def wasm_library(name, deps, **kwargs):
    # Keep the native dependency lists explicit for bootstrap/steps.sh.
    rattle_library(
        name = name,
        deps = select({
            "//compiler:wasm32": ["//bazel:std" if dep == "//library/std" else dep for dep in deps],
            "//conditions:default": deps,
        }),
        logic = select({
            "//compiler:wasm32": "//compiler:wasm_logic",
            "//conditions:default": "//compiler:wasm_native_logic",
        }),
        **kwargs
    )
