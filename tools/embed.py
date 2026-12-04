#!/usr/bin/env python3
"""
tools/embed.py -- pack all src/**/*.janet into a single raw-DEFLATE compressed
Janet module (src/kernel/embedded_assets.janet).
"""
import os
import pathlib
import sys
import zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC_DIR = os.path.join(ROOT, "src")
OUT_PATH = os.path.join(SRC_DIR, "kernel", "embedded_assets.janet")

def janet_bytes_literal(data: bytes) -> str:
    out = ['"']
    for b in data:
        if b == 0x22:
            out.append('\\"')
        elif b == 0x5C:
            out.append('\\\\')
        elif b == 0x0A:
            out.append('\\n')
        elif b == 0x0D:
            out.append('\\r')
        elif b == 0x09:
            out.append('\\t')
        elif 0x20 <= b <= 0x7E:
            out.append(chr(b))
        else:
            out.append(f"\\x{b:02x}")
    out.append('"')
    return "".join(out)

# Per-target packing.
#
# `embedded_assets` is the source tree the running image can read through the
# `source` tool and the module loader. It is not a release tarball: a target only
# needs the files it can actually reach. Packing everything meant the embedded
# image carried 23 modules it never imports -- 37 KB of dead weight in the one
# build where bytes are the constraint.
#
#   ONTROP_TARGET=desktop   (default) pack everything except the embedded entry
#   ONTROP_TARGET=embedded  pack only the closure reachable from the embedded entry
#
# The closure is computed from real `import` statements, not a hand-kept list, so
# adding a module to the embedded path automatically adds it here.

import re

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import strip_comments

# Packing is what ships: the image carries source so the runtime can read it
# through `source` and the module loader. Comments are for readers of the
# repository, not for the bytes in the binary, so they are stripped on the way
# in. The .janet files on disk keep their comments -- only the packed copy loses
# them.
STRIP_SUFFIXES = {".janet"}


def read_for_packing(path):
    data = open(path, "rb").read()
    if pathlib.Path(path).suffix not in STRIP_SUFFIXES:
        return data
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        return data
    rule = strip_comments.RULES.get(pathlib.Path(path).suffix)
    if rule is None:
        return data
    return strip_comments.clean_blank_runs(
        strip_comments.strip(text, rule)
    ).encode("utf-8")


# Only `.janet` has a comment rule. `STRIP_SUFFIXES` above gates this, so a
# Markdown skill file is packed verbatim: `.md` has no comment syntax, and
# running the Janet rule over it would delete every `#` heading.



def _imports(path):
    """Local `import` targets of a `.janet` file, as source-relative paths."""
    try:
        src = open(path, encoding="utf-8").read()
    except OSError:
        return []
    return re.findall(r"^\(import\s+(\.[^\s)]+)", src, re.M)


def embedded_closure():
    """Every source file reachable from `main-embedded.janet` via `import`."""
    seen = set()

    def walk(rel):
        if rel in seen or rel == "kernel/embedded_assets.janet":
            return
        full = os.path.join(SRC_DIR, rel)
        if not os.path.isfile(full):
            return
        seen.add(rel)
        for imp in _imports(full):
            target = os.path.normpath(
                os.path.join(os.path.dirname(rel), imp)
            ).replace(os.sep, "/")
            if not target.endswith(".janet"):
                target += ".janet"
            if target.startswith("../"):
                target = target[3:]
            walk(target)

    walk("main-embedded.janet")

    # `.md` assets are not reachable through `import`: the skills loader reads
    # them by name at runtime, so a closure built only from imports would drop
    # them and the embedded build would fail the first time a skill is loaded.
    for dp, _, fns in os.walk(SRC_DIR):
        for fn in fns:
            if fn.endswith(".md"):
                seen.add(
                    os.path.relpath(os.path.join(dp, fn), SRC_DIR).replace(os.sep, "/")
                )
    return seen


def exclusions():
    target = os.environ.get("ONTROP_TARGET", "desktop")
    if target == "embedded":
        closure = embedded_closure()
        everything = {
            os.path.relpath(os.path.join(dp, fn), SRC_DIR).replace(os.sep, "/")
            for dp, _, fns in os.walk(SRC_DIR)
            for fn in fns
            if fn.endswith(".janet") or fn.endswith(".md")
        }
        return everything - closure
    # Entry points and frontends that only the embedded build can reach. The
    # desktop binary never imports either file, so it must not carry their bytes.
    return {
        "main-embedded.janet",
        "mods/frontends/headless.janet",
    }


def main():
    entries = []
    chunks = []
    offset = 0
    skip = exclusions()

    janet_files = []
    for dirpath, _, filenames in os.walk(SRC_DIR):
        for fn in filenames:
            if not (fn.endswith(".janet") or fn.endswith(".md")):
                continue
            full = os.path.join(dirpath, fn)
            rel = os.path.relpath(full, SRC_DIR).replace(os.sep, "/")
            if rel == "kernel/embedded_assets.janet":
                continue
            if rel in skip:
                continue
            janet_files.append((rel, full))

    janet_files.sort(key=lambda x: x[0])

    for rel, full in janet_files:
        data = read_for_packing(full)
        entries.append((rel, offset, len(data)))
        chunks.append(data)
        offset += len(data)

    raw = b"".join(chunks)
    comp = zlib.compressobj(9, zlib.DEFLATED, -15)
    compressed = comp.compress(raw) + comp.flush()

    manifest_lines = [f'  ["{rel}" {off} {length}]' for rel, off, length in entries]

    content = (
        "# generated by tools/embed.py -- do not edit\n"
        f"(def raw-size {len(raw)})\n"
        "(def manifest\n  @[\n" + "\n".join(manifest_lines) + "\n  ])\n"
        f"(def compressed {janet_bytes_literal(compressed)})\n"
    )

    os.makedirs(os.path.dirname(OUT_PATH), exist_ok=True)
    with open(OUT_PATH, "w", encoding="utf-8") as f:
        f.write(content)

    print(
        f"embedded {len(entries)} assets ({len(raw)} -> {len(compressed)} bytes) -> {os.path.relpath(OUT_PATH, ROOT)}"
    )

if __name__ == "__main__":
    main()
