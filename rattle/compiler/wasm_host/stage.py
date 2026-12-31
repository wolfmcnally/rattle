#!/usr/bin/env python3
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
"""Stage the self-hosted wasm32 compiler source tree directly from this fork."""

from __future__ import annotations

import argparse
import io
import json
import os
import stat
import subprocess
from hashlib import sha256
from pathlib import Path
from tempfile import TemporaryDirectory

MANIFEST_REL = "rattle/compiler/wasm_host/manifest.json"
HOST_PREFIX = "rattle/compiler/wasm_host/"
STAMP_FILE = "compiler_source/lib.rt"


def _git(fork: Path, *args: str, data: bytes = b"") -> bytes:
    return subprocess.check_output(
        ["git", "--no-replace-objects", "-C", str(fork), *args], input=data
    )


def _git_blobs(fork: Path, rev: str, names: list[str]) -> dict[str, bytes]:
    if not names:
        return {}
    requests = "".join(f"{rev}:{name}\n" for name in names).encode()
    stream = io.BytesIO(_git(fork, "cat-file", "--batch", "--follow-symlinks", data=requests))
    files: dict[str, bytes] = {}
    for name in names:
        header = stream.readline().split()
        if len(header) != 3 or header[1] != b"blob":
            raise ValueError(f"expected a source blob at {rev}:{name}")
        files[name] = stream.read(int(header[2]))
        if stream.read(1) != b"\n":
            raise ValueError(f"incomplete Git object for {rev}:{name}")
    if stream.read():
        raise ValueError("unexpected Git output")
    return files


def _load_sources(fork: Path, rev: str | None) -> tuple[list[str], object]:
    if rev is None:
        raw = (
            _git(fork, "ls-files", "-co", "--exclude-standard", "-z", "--", "rattle")
            .decode()
            .removesuffix("\0")
        )
        names = [n for n in raw.split("\0") if n]
        root = fork.resolve(strict=True)

        def fetch(paths: list[str]) -> dict[str, bytes]:
            out: dict[str, bytes] = {}
            for rel in paths:
                target = (root / rel).resolve(strict=True)
                try:
                    target.relative_to(root)
                except ValueError as err:
                    raise ValueError(f"source path escapes fork root: {rel}") from err
                if not target.is_file():
                    raise ValueError(f"expected regular file: {rel}")
                out[rel] = target.read_bytes()
            return out

        return names, fetch

    raw = _git(fork, "ls-tree", "-rz", "--name-only", rev).decode().removesuffix("\0")
    names = raw.split("\0") if raw else []
    return names, lambda paths: _git_blobs(fork, rev, paths)


def tree_digest(files: dict[str, bytes]) -> str:
    manifest = "".join(f"{sha256(files[name]).hexdigest()}  {name}\n" for name in sorted(files))
    return sha256(manifest.encode()).hexdigest()


def read_tree(root: Path) -> dict[str, bytes]:
    files: dict[str, bytes] = {}
    if not stat.S_ISDIR(root.lstat().st_mode):
        raise ValueError("expected a real source directory")
    for path in root.rglob("*"):
        mode = path.lstat().st_mode
        if stat.S_ISDIR(mode):
            continue
        if not stat.S_ISREG(mode) or path.name == "logic.args":
            raise ValueError(f"unexpected entry: {path}")
        files[path.relative_to(root).as_posix()] = path.read_bytes()
    return files


def write_tree(root: Path, files: dict[str, bytes]) -> None:
    for name, data in files.items():
        dest = root / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        with dest.open("xb") as output:
            output.write(data)


def assemble(fork: Path, rev: str | None = "HEAD") -> tuple[dict[str, bytes], str, str]:
    """Assemble the complete hosted compiler source dictionary and return (files, tree_sha, stamp)."""
    names, fetch = _load_sources(fork, rev)
    if MANIFEST_REL not in names:
        raise ValueError(f"missing hosted compiler manifest: {MANIFEST_REL}")
    manifest = json.loads(fetch([MANIFEST_REL])[MANIFEST_REL].decode("utf-8"))
    roots: dict[str, str] = manifest["roots"]
    omitted = set(manifest["omit"])
    overlays: list[str] = manifest["overlays"]
    crate_overlays: dict[str, str] = manifest.get("crate_overlays", {})

    projection: dict[str, str] = {}
    for crate, directory in roots.items():
        prefix = directory + "/"
        for name in names:
            if name.startswith(prefix) and name.endswith(".rt"):
                target = crate + "/" + name.removeprefix(prefix)
                if target not in omitted:
                    projection[target] = name

    overlay_paths = {rel: HOST_PREFIX + rel for rel in overlays}
    overlap = sorted(set(overlay_paths) & set(crate_overlays))
    if overlap:
        raise ValueError(f"conflicting overlay targets: {overlap[:5]}")
    overlay_paths.update(crate_overlays)
    missing_overlays = [rel for rel, src in overlay_paths.items() if src not in names]
    if missing_overlays:
        raise ValueError(f"missing hosted overlay sources: {missing_overlays[:5]}")

    wanted = sorted(set(projection.values()) | set(overlay_paths.values()))
    blobs = fetch(wanted)
    files: dict[str, bytes] = {dst: blobs[src] for dst, src in projection.items()}
    for rel, src in overlay_paths.items():
        files[rel] = blobs[src]

    # Core proof/spec indices depend only on .antt paths under rattle/library/core/.
    def core_index(section: str) -> list[str]:
        prefix = f"rattle/library/core/{section}/"
        rows = [
            n.removeprefix(prefix) for n in names if n.startswith(prefix) and n.endswith(".antt")
        ]
        return [f"{n}=library/core/{section}/{n}\n" for n in sorted(rows)]

    proofs = core_index("proofs")
    impls = [f"../proofs/{line}" for line in proofs if line.startswith(("Impls.antt=", "Impls/"))]
    files["rattle/proofs.list"] = "".join(proofs).encode("utf-8")
    files["rattle/specs.list"] = "".join(core_index("specs") + impls).encode("utf-8")

    # Compute the non-self-referential compiler source identity before writing compiler_source/lib.rt.
    files.pop(STAMP_FILE, None)
    source_identity = tree_digest(files)
    stamp = f"wasm-{source_identity}"
    files[STAMP_FILE] = f'#![dialect(Rust)]\npub const HASH: &[u8] = b"{stamp}";\n'.encode("utf-8")
    return files, tree_digest(files), stamp


def stage(fork: Path, out: Path, *, rev: str | None = "HEAD") -> tuple[str, str]:
    """Stage the hosted compiler tree atomically into a new directory `out`."""
    if os.path.lexists(out):
        raise FileExistsError(out)
    files, digest, stamp = assemble(fork, rev=rev)
    out.parent.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(dir=out.parent) as scratch:
        tree = Path(scratch) / "tree"
        write_tree(tree, files)
        if os.path.lexists(out):
            raise FileExistsError(out)
        tree.rename(out)
    return digest, stamp


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fork", required=True, type=Path, help="Path to the rattle fork root")
    parser.add_argument("--out", required=True, type=Path, help="New output directory to populate")
    parser.add_argument(
        "--rev",
        default="HEAD",
        help="Git revision to stage (pass --working-tree to read uncommitted files)",
    )
    parser.add_argument(
        "--working-tree",
        action="store_true",
        help="Stage directly from the working tree instead of a Git revision",
    )
    args = parser.parse_args(argv)
    rev = None if args.working_tree else args.rev
    digest, stamp = stage(args.fork, args.out, rev=rev)
    print(json.dumps({"tree_sha256": digest, "stamp": stamp}, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
