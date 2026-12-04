#!/usr/bin/env python3
"""tools/strip_comments.py -- remove comments from source files.

A lexer-based stripper, because the alternative (line regexes) breaks on the
many string literals in this repository that contain the comment character.
The lexer tracks only what it must: string, long-string, char-literal and
comment state. Everything else is copied through byte for byte.

Usage:
  strip_comments.py <file> [...]          strip in place
  strip_comments.py --check <file> [...]  report only, exit 1 if any change
"""

import sys
import pathlib

C_LIKE = {
    "line": "//",
    "blocks": [("/*", "*/")],
    "chars": [('"', '"', True), ("'", "'", True)],
}

HASH_LIKE = {
    "line": "#",
    "blocks": [],
    "chars": [('"', '"', True), ("'", "'", True)],
    "line_word_start": True,
}

JANET = {
    "line": "#",
    "blocks": [],
    "chars": [('"', '"', True), ("`", "`", False), ("@\"", '"', True)],
}

RULES = {
    ".c": C_LIKE, ".h": C_LIKE,
    ".py": HASH_LIKE, ".sh": HASH_LIKE, ".yml": HASH_LIKE, ".yaml": HASH_LIKE,
    ".janet": JANET,
}

SHEBANG_FILES = set()

def strip(text, rule):
    out = []
    i = 0
    n = len(text)
    chars = rule["chars"]

    if text.startswith("#!"):
        nl = text.find("\n")
        if nl < 0:
            return text
        out.append(text[:nl + 1])
        i = nl + 1

    while i < n:

        matched = False
        for kw in rule["blocks"]:
            opener, closer = kw[0], kw[1]
            if text.startswith(opener, i):
                if len(kw) > 2 and kw[2]:

                    depth = 0
                    j = i
                    while j < n:
                        if text.startswith(opener, j):
                            depth += 1
                            j += len(opener)
                        elif text.startswith(closer, j):
                            depth -= 1
                            j += len(closer)
                            if depth == 0:
                                break
                        else:
                            j += 1
                else:
                    j = text.find(closer, i + len(opener))
                    j = n if j < 0 else j + len(closer)
                _newlines(out, text, i, j)
                i = j
                matched = True
                break
        if matched:
            continue

        for open_tok, close_tok, escapes in chars:
            if text.startswith(open_tok, i):
                j = i + len(open_tok)
                while j < n:
                    if escapes and text[j] == "\\":
                        j += 2
                        continue
                    if text.startswith(close_tok, j):
                        j += len(close_tok)
                        break
                    j += 1
                out.append(text[i:j])
                i = j
                matched = True
                break
        if matched:
            continue

        lcs = [rule["line"]] + rule.get("extra_lines", []) if rule["line"] else []
        hit = None
        for lc in lcs:
            if not text.startswith(lc, i):
                continue
            if rule.get("line_word_start") and not (
                    i == 0 or text[i - 1] in " \t\n(;{[,"):
                continue
            hit = lc
            break
        if hit:
            j = text.find("\n", i)
            j = n if j < 0 else j
            _newlines(out, text, i, j)
            i = j
            continue

        out.append(text[i])
        i += 1

    return "".join(out)

def _newlines(out, text, start, end):
    """Keep the newlines a removed span contained, so line numbers survive."""
    out.append("\n" * text.count("\n", start, end))

def clean_blank_runs(text):
    """Collapse runs of blank lines left where whole-line comments were."""
    lines = text.split("\n")
    res = []
    blank = 0
    for ln in lines:
        ln = ln.rstrip()
        if ln == "":
            blank += 1
            if blank > 1:
                continue
        else:
            blank = 0
        res.append(ln)
    return "\n".join(res)

def main():
    args = sys.argv[1:]
    check = False
    if args and args[0] == "--check":
        check = True
        args = args[1:]
    if not args:
        sys.exit(__doc__)

    changed = []
    for a in args:
        p = pathlib.Path(a)
        rule = RULES.get(p.suffix)
        if rule is None:
            continue
        src = p.read_text()
        dst = clean_blank_runs(strip(src, rule))
        if dst != src:
            changed.append(str(p))
            if not check:
                p.write_text(dst)

    for c in changed:
        print(("would change " if check else "stripped ") + c)
    if check and changed:
        sys.exit(1)

if __name__ == "__main__":
    main()
