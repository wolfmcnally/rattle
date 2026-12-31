#!/usr/bin/env python3
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
"""Run one isolated wasm32/wasm32-wasi compiler action for Bazel."""

from __future__ import annotations

import argparse
import ctypes
import errno
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

PROVED_NOTICE = b"note: proved closed wasm32 module (WasmIsBuiltFrom)"
CLOSED_NOTICE = (
    b"checked closed wasm32 MIR. Layout, translation, "
    b"external calls and output bytes are unverified"
)
SCOPED_NOTICE = (
    b"the checked claim covers the sequential MIR only. "
    b"Scoped threads, translation and output bytes are unverified"
)
WASI_NOTES = {
    "build-wasi": b"note: unverified WASI build. No proof or verdict\n",
    "link-wasi": b"note: unverified WASI link. No proof or verdict\n",
}

_CLONEFILE = None
if sys.platform == "darwin":
    _CLONEFILE = ctypes.CDLL(None, use_errno=True).clonefile
    _CLONEFILE.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_int]


def copy_file(source: Path, target: Path) -> None:
    """Copy a Bazel input into the action's writable out/ without mutating execroot."""
    resolved = source.resolve(strict=True)
    if not resolved.is_file():
        raise ValueError(f"expected regular file input: {source}")
    target.parent.mkdir(parents=True, exist_ok=True)
    if _CLONEFILE is not None:
        if _CLONEFILE(os.fsencode(resolved), os.fsencode(target), 0) == 0:
            return
        err = ctypes.get_errno()
        if err not in (errno.EXDEV, errno.ENOTSUP, errno.ENOSYS):
            raise OSError(err, os.strerror(err), resolved)
    shutil.copyfile(resolved, target)


def check_diagnostics(
    step: str,
    compiler_args: list[str],
    data: bytes,
    *,
    verdict_mode: str | None = None,
) -> bytes | None:
    if step in WASI_NOTES:
        if data != WASI_NOTES[step]:
            raise ValueError(f"unexpected {step} diagnostics")
        return None
    if step == "interface":
        if data:
            raise ValueError("unexpected interface diagnostics")
        return None
    if not re.search(rb"(?m)^native antt accepted=true, interface=\d+, errors=0$", data):
        raise ValueError("missing successful AnTT receipt")
    if re.search(rb"(?i)warning|accepted=false|^error:", data, re.M):
        raise ValueError("compiler diagnostics need attention")
    if step == "verdict":
        if verdict_mode not in ("proved", "unproved"):
            raise ValueError("verdict step requires --verdict-mode proved|unproved")
        has_unproved_flag = "--unproved" in compiler_args
        if verdict_mode == "proved":
            if has_unproved_flag:
                raise ValueError("proved verdict unexpectedly received --unproved")
            if PROVED_NOTICE not in data:
                raise ValueError("missing proved wasm32 emission receipt")
            if b"unverified" in data.lower():
                raise ValueError("proved verdict emitted unverified disclaimer")
            return PROVED_NOTICE
        if not has_unproved_flag:
            raise ValueError("unproved verdict missing --unproved")
        if PROVED_NOTICE in data:
            raise ValueError("unproved verdict unexpectedly emitted proved receipt")
        notice = SCOPED_NOTICE if "--scoped-join" in compiler_args else CLOSED_NOTICE
        if notice not in data:
            raise ValueError("missing unverified verdict scope notice")
        return b"note: " + notice
    return None


def parse_mapping(spec: str) -> tuple[str, Path]:
    name, sep, path = spec.partition("=")
    if not sep or not name or "/" in name or name in (".", ".."):
        raise ValueError(f"invalid mapping: {spec!r}")
    return name, Path(path)


def canonical_logic_dir(name: str, orig_dir: str) -> str:
    if name == "RattleCallTable":
        return "build/call-table/src"
    parts = orig_dir.split("/")
    if len(parts) >= 3 and parts[0] == "external":
        return "/".join(parts[2:])
    return orig_dir


def rewrite_logic_args(compiler_args: list[str]) -> tuple[list[str], dict[str, str], str | None]:
    """Map Bazel external/bazel-out logic paths to canonical relative paths for hosted Wasm."""
    rewritten = list(compiler_args)
    dir_map: dict[str, str] = {}
    hashes_orig: str | None = None
    i = 0
    while i < len(rewritten):
        tok = rewritten[i]
        if tok == "--logic" and i + 1 < len(rewritten):
            name, sep, orig_dir = rewritten[i + 1].partition("=")
            if sep:
                canon = canonical_logic_dir(name, orig_dir)
                dir_map[orig_dir.rstrip("/") + "/"] = canon.rstrip("/") + "/"
                rewritten[i + 1] = f"{name}={canon}"
            i += 2
        elif tok == "--logic-hashes" and i + 1 < len(rewritten):
            hashes_orig = rewritten[i + 1]
            rewritten[i + 1] = "inputs/logic.hashes"
            i += 2
        else:
            i += 1
    return rewritten, dir_map, hashes_orig


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", type=Path, required=True)
    parser.add_argument("--validator", type=Path)
    parser.add_argument("--inputs-file", type=Path)
    parser.add_argument("--step", required=True)
    parser.add_argument("--verdict-mode", choices=("proved", "unproved"))
    parser.add_argument("--stage", action="append", default=[])
    parser.add_argument("--overlay", action="append", default=[])
    parser.add_argument("--collect", action="append", default=[])
    if "--" not in argv:
        parser.error("expected `--` before compiler arguments")
    split = argv.index("--")
    args = parser.parse_args(argv[:split])
    compiler_args = argv[split + 1 :]
    if not compiler_args:
        parser.error("missing compiler arguments")

    execroot = Path.cwd().resolve()
    compiler = args.compiler.resolve(strict=True)
    validator = args.validator.resolve(strict=True) if args.validator else None
    stages = [parse_mapping(spec) for spec in args.stage]
    overlays: list[tuple[Path, Path]] = []
    for spec in args.overlay:
        src, sep, dest = spec.partition("=")
        if not sep or not src or not dest or dest.startswith("/") or ".." in Path(dest).parts:
            raise ValueError(f"invalid overlay: {spec!r}")
        overlays.append((Path(src), Path(dest)))
    collects = [parse_mapping(spec) for spec in args.collect]
    compiler_args, dir_map, hashes_orig = rewrite_logic_args(compiler_args)
    dir_prefixes = sorted(dir_map.items(), key=lambda item: len(item[0]), reverse=True)

    with tempfile.TemporaryDirectory(prefix="wasm-step.") as tmp:
        tmp_path = Path(tmp).resolve()
        in_dir = tmp_path / "in"
        in_dir.mkdir(mode=0o700)
        out_dir = tmp_path / "out"
        out_dir.mkdir(mode=0o700)

        staged_sources = {src.as_posix() for _, src in stages}
        if args.inputs_file is not None:
            for line in args.inputs_file.read_text(encoding="utf-8").splitlines():
                rel = line.strip()
                if not rel or rel in staged_sources or rel.endswith(".oantt"):
                    continue
                if hashes_orig is not None and rel == hashes_orig:
                    dest_rel = "inputs/logic.hashes"
                else:
                    dest_rel = rel
                    for orig_prefix, canon_prefix in dir_prefixes:
                        if rel.startswith(orig_prefix):
                            dest_rel = canon_prefix + rel[len(orig_prefix) :]
                            break
                copy_file(execroot / rel, in_dir / dest_rel)

        for src, dest in overlays:
            if src == dest:
                continue
            target = in_dir / dest
            if target.exists():
                raise ValueError(f"duplicate overlay destination {dest}")
            copy_file(execroot / src, target)

        for name, src in stages:
            dest = out_dir / name
            if dest.exists():
                raise ValueError(f"duplicate staged input {name}")
            copy_file(execroot / src, dest)

        env = dict(os.environ)
        env["RATTLE_OUT_DIR"] = str(out_dir)
        env["LC_ALL"] = "C"
        result = subprocess.run(
            [str(compiler), *compiler_args],
            cwd=in_dir,
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        if result.returncode != 0:
            sys.stderr.buffer.write(result.stdout)
            return result.returncode
        try:
            verdict_status = check_diagnostics(
                args.step, compiler_args, result.stdout, verdict_mode=args.verdict_mode
            )
        except ValueError as err:
            sys.stderr.buffer.write(result.stdout)
            sys.stderr.write(f"wasm_step: {err}\n")
            return 1
        if verdict_status is not None:
            sys.stderr.buffer.write(verdict_status + b"\n")

        for name, dst in collects:
            produced = out_dir / name
            if produced.is_symlink() or not produced.is_file():
                sys.stderr.write(f"wasm_step: missing expected output out/{name}\n")
                return 1
            if name.endswith(".wasm") and validator is not None:
                val_env = dict(os.environ)
                val_env["LC_ALL"] = "C"
                val = subprocess.run(
                    [str(validator), "validate", str(produced)],
                    env=val_env,
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT,
                )
                if val.returncode != 0:
                    sys.stderr.buffer.write(val.stdout)
                    return val.returncode
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.move(str(produced), str(dst))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
