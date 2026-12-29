#!/bin/bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0

# Prints a short hash of the files' names and contents, whatever their order. A generated file counts by its
# place in the tree, which Bazel and the bootstrap put under other folders.
set -euo pipefail

if command -v sha256sum >/dev/null 2>&1; then
  sha256_cmd=(sha256sum)
else
  sha256_cmd=(shasum -a 256)
fi

hash=$("${sha256_cmd[@]}" "$@" | sed -E 's#  (bazel-out/[^/]+/bin/|build/)?(external/[^/]+/)?#  #' | LC_ALL=C sort | "${sha256_cmd[@]}")
printf %s "${hash:0:16}"
