#!/bin/sh
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
set -eu

prefix="${RATTLE_PREFIX:-${HOME:-}/.local/opt/rattle}"
if [ -n "${RATTLE_HOST:-}" ]; then
  host="$RATTLE_HOST"
elif [ -x "${HOME:-}/.local/opt/rattle-dev/bin/rattle-host" ]; then
  host="${HOME}/.local/opt/rattle-dev/bin/rattle-host"
else
  host="${prefix}/libexec/rattle/rattle-host"
fi
wasm="${RATTLE_WASM:-${prefix}/libexec/rattle/rattle.wasm}"
out="${RATTLE_OUT_DIR:-$PWD/out}"

if [ ! -x "$host" ]; then
  echo "rattle_wasm: missing executable rattle-host at $host (set RATTLE_PREFIX or RATTLE_HOST)" >&2
  exit 1
fi
if [ ! -f "$wasm" ]; then
  echo "rattle_wasm: missing rattle.wasm at $wasm (set RATTLE_PREFIX or RATTLE_WASM)" >&2
  exit 1
fi

exec "$host" --dir "$PWD::." --rw-dir "$out::out" -- "$wasm" "$@"
