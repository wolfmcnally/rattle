# SPDX-License-Identifier: Apache-2.0

"""Build the shared MIR crates against the selected target's library and logic."""

load("//bazel:rules.bzl", "rattle_library")

def mir_library(name, deps, **kwargs):
    # Keep the native dependency lists explicit for bootstrap/steps.sh.
    rattle_library(
        name = name,
        deps = select({
            "//compiler:wasm32": ["//bazel:std" if dep == "//library/std" else dep for dep in deps],
            "//conditions:default": deps,
        }),
        logic = select({
            "//compiler:wasm32": "//compiler:wasm_front_logic",
            "//conditions:default": "//compiler:front_logic",
        }),
        **kwargs
    )
