#!/bin/sh
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
set -eu

prefix="${RATTLE_PREFIX:-${HOME:-}/.local/opt/rattle}"
if [ -n "${RATTLE_ANTT:-}" ]; then
  antt="$RATTLE_ANTT"
elif [ -x "${HOME:-}/.local/opt/rattle-dev/bin/antt" ]; then
  antt="${HOME}/.local/opt/rattle-dev/bin/antt"
elif [ -x "${prefix}/libexec/rattle/antt" ]; then
  antt="${prefix}/libexec/rattle/antt"
elif command -v antt >/dev/null 2>&1; then
  antt="$(command -v antt)"
else
  echo "rattle_antt: missing executable antt (set RATTLE_ANTT or install into ~/.local/opt/rattle-dev/bin/antt)" >&2
  exit 1
fi

exec "$antt" "$@"
