#!/bin/sh
# Anti-regression gates for the prebuilt ontrop image.
#
# gate a: the binary must not contain the build machine's $HOME. A module that
#         evaluates (os/getenv "HOME") / paths/* in a top-level def freezes the
#         builder's path into the image; users then hit
#         "Permission denied: /Users/runner" at startup.
# gate b: the binary must boot and work with a brand-new isolated $HOME, and
#         must not write to the real $HOME.
#
# usage: sh tools/check-image.sh <binary> [more binaries...]
#        ONTROP_GATE_RUN_BIN=<binary> picks which image is executed (default: $1)

set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

if [ "$#" -lt 1 ]; then
  printf 'usage: sh tools/check-image.sh <binary> [more binaries...]\n' >&2
  exit 2
fi

if [ -z "${HOME:-}" ]; then
  printf 'error: HOME is not set; cannot run the build-home gate\n' >&2
  exit 1
fi

if ! command -v strings >/dev/null 2>&1; then
  printf 'error: strings(1) is required for the build-home gate\n' >&2
  exit 1
fi

# ---- gate a: no build-machine $HOME baked into the image -------------------
for bin in "$@"; do
  if [ ! -f "$bin" ]; then
    printf 'error: %s not found\n' "$bin" >&2
    exit 1
  fi
  if strings "$bin" | grep -Fq "$HOME"; then
    printf 'error: %s contains the build machine HOME path (%s)\n' "$bin" "$HOME" >&2
    printf '       a module cached $HOME at image build time; use a defn and read it at runtime.\n' >&2
    printf '       offending strings:\n' >&2
    strings "$bin" | grep -F "$HOME" | head -n 5 >&2
    exit 1
  fi
done
printf 'gate a ok: no build-home path in %s\n' "$*"

# ---- gate b: boot under a fresh isolated $HOME -----------------------------
RUN_BIN="${ONTROP_GATE_RUN_BIN:-$1}"
SCRIPT="$ROOT/examples/mock-hello.janet"
ISO=$(mktemp -d "${TMPDIR:-/tmp}/ontrop-home.XXXXXX")
STAMP="$ISO/.gate-stamp"
OUT="$ISO/.gate-out"
ERR="$ISO/.gate-err"
trap 'rm -rf "$ISO"' EXIT HUP INT TERM

touch "$STAMP"
sleep 1
if ! env -u XDG_CONFIG_HOME -u XDG_DATA_HOME \
     -u ONTROP_SESSION_DIR -u ONTROP_SNAPSHOT_DIR \
     -u ONTROP_MODS_DIR -u ONTROP_INIT_FILE -u ONTROP_CONFIG \
     -u ONTROP_API_KEY -u OPENAI_API_KEY \
     HOME="$ISO" "$RUN_BIN" --provider mock --no-setup --no-color \
     --script "$SCRIPT" -p "hi" >"$OUT" 2>"$ERR"; then
  printf 'error: %s failed to start with a fresh HOME (%s)\n' "$RUN_BIN" "$ISO" >&2
  cat "$ERR" >&2
  exit 1
fi

if ! grep -q 'Hello! I am ontrop' "$OUT"; then
  printf 'error: %s produced no expected output under a fresh HOME\n' "$RUN_BIN" >&2
  cat "$OUT" >&2
  cat "$ERR" >&2
  exit 1
fi

# Positive proof: the process resolved HOME at runtime and used the isolated one.
if ! ls "$ISO"/.ontrop/sessions/*.janetl >/dev/null 2>&1; then
  printf 'error: %s did not create its session under the isolated HOME (%s)\n' "$RUN_BIN" "$ISO" >&2
  printf '       it may still be using a cached HOME path.\n' >&2
  exit 1
fi

# Negative proof: nothing under the real $HOME changed during the run.
if [ -d "$HOME/.ontrop" ]; then
  TOUCHED=$(find "$HOME/.ontrop" -newer "$STAMP" 2>/dev/null || true)
  if [ -n "$TOUCHED" ]; then
    printf 'error: %s wrote to the real HOME (%s/.ontrop) during the isolated run\n' "$RUN_BIN" "$HOME" >&2
    printf '%s\n' "$TOUCHED" >&2
    exit 1
  fi
fi

printf 'gate b ok: %s booted with a fresh HOME and did not touch %s/.ontrop\n' "$RUN_BIN" "$HOME"
