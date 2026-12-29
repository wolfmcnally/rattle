#!/bin/sh
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
set -eu

prefix="${RATTLE_PREFIX:-${HOME:-}/.local/opt/rattle}"
tools="${RATTLE_WASM_TOOLS:-${prefix}/libexec/rattle/wasm-tools}"

if [ ! -x "$tools" ]; then
  echo "wasm_tools: missing executable wasm-tools at $tools (set RATTLE_PREFIX or RATTLE_WASM_TOOLS)" >&2
  exit 1
fi

exec "$tools" "$@"
