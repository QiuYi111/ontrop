#!/usr/bin/env python3
"""tools/patch_janet.py -- add OntropLiveFn support to Janet's amalgamated build.

The Janet build used by ontrop is amalgamated: every src/core/*.c is concatenated
into .build/janet-1.43.1/build/c/janet.c. This script patches that generated file
idempotently, so it can run after every amalgam regeneration.

Two changes:

  1. Insert c/live_fn.c + c/live_fn.h right after the amalgam's own headers, so
     `ontrop_live_fn_unwrap` is declared and defined before the VM uses it.
  2. Unwrap live-fn cells at the VM's call entry points (JOP_CALL, JOP_TAILCALL).
     The unwrap is a no-op for every other type, so Janet semantics are unchanged
     when no live-fn is involved.

Usage: python3 tools/patch_janet.py <janet-src-dir>
"""

import pathlib
import sys

MARKER = "/* === ONTROP LIVE-FN PATCH === */"

UNWRAP = "callee = ontrop_live_fn_unwrap(callee);"

INSERT_AFTER = "JANET_API int janet_init(void) {"

def patch_vm(src: str) -> str:
    """Insert the unwrap hook in JOP_CALL and JOP_TAILCALL."""
    kw = """        if (janet_checktype(callee, JANET_KEYWORD)) {
            vm_commit();
            callee = resolve_method(callee, fiber);
        }
"""
    if src.count(kw) != 2:
        sys.exit("patch_janet: expected 2 keyword-resolve blocks in VM, found %d"
                 % src.count(kw))
    src = src.replace(kw, kw + "        " + UNWRAP + "\n", 2)
    return src


def patch_fiber_new(src: str) -> str:
    """Unwrap a cell in `fiber/new`, keeping the type check.

    The original refuses a non-function with a panic. Unwrapping first and then
    taking the function with `janet_getfunction` preserves that: an integer, a
    cfunction, or a cell bound to a cfunction all still raise instead of reading
    an unrelated pointer out of the Janet union.
    """
    old = """    janet_arity(argc, 1, 3);
    JanetFunction *func = janet_getfunction(argv, 0);
    JanetFiber *fiber;"""
    new = """    janet_arity(argc, 1, 3);
    Janet fval = ontrop_unwrap_live_fn(argv[0]);
    JanetFunction *func = janet_getfunction(&fval, 0);
    JanetFiber *fiber;"""
    if src.count(old) != 1:
        sys.exit("patch_janet: fiber/new anchor matched %d times" % src.count(old))
    return src.replace(old, new, 1)

def main():
    if len(sys.argv) != 2:
        sys.exit("usage: patch_janet.py <janet-src-dir>")
    root = pathlib.Path(sys.argv[1])
    amalgam = root / "build" / "c" / "janet.c"
    here = pathlib.Path(__file__).resolve().parent.parent
    live_c = (here / "c" / "live_fn.c").read_text()
    live_h = (here / "c" / "live_fn.h").read_text()

    if not amalgam.exists():
        sys.exit("patch_janet: %s not found (build Janet first)" % amalgam)

    src = amalgam.read_text()
    if MARKER in src:
        print("patch_janet: already patched")
        return

    src = patch_vm(src)
    src = patch_fiber_new(src)

    live_c = live_c.replace('#include "janet.h"', "/* janet.h already included */")
    live_c = live_c.replace('#include "live_fn.h"', "")
    live_h = live_h.replace('#include "janet.h"', "/* janet.h already included */")

    block = (MARKER + "\n"
             + live_h + "\n"
             + live_c + "\n"
             + "/* === ONTROP LIVE-FN PATCH END === */\n")

    env_anchor = """    /* Memoize */
    janet_gcroot(marsh_out);
    JanetTable *env = janet_unwrap_table(marsh_out);
    janet_vm.core_env = env;
"""
    if src.count(env_anchor) != 1:
        sys.exit("patch_janet: core-env anchor matched %d times" % src.count(env_anchor))
    src = src.replace(env_anchor,
                      env_anchor +
                      "    ontrop_live_fn_init();\n" +
                      "    ontrop_live_fn_register_cfuns(env);\n" +
                      "    ontrop_live_fn_register_image_dicts(env);\n", 1)

    anchor = "/* src/core/corelib.c */"
    if src.count(anchor) != 1:
        sys.exit("patch_janet: corelib.c section marker matched %d times" % src.count(anchor))
    src = src.replace(anchor, block + "\n" + anchor, 1)

    amalgam.write_text(src)
    print("patch_janet: patched %s" % amalgam)

if __name__ == "__main__":
    main()
