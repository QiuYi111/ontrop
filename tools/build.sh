#!/bin/sh

set -eu
VERSION=1.43.1
ROOT=$(cd "$(dirname "$0")/.." && pwd)
BUILD_DIR="$ROOT/.build"
SRC_DIR="${JANET_SRC:-$BUILD_DIR/janet-$VERSION}"
JANET_BIN="$SRC_DIR/build/janet"
LIB="$SRC_DIR/build/libjanet.a"

case "$(uname -s)" in
  Darwin)
    PLATFORM_FLAGS="-mmacosx-version-min=11.0"
    LINK_GC="-Wl,-dead_strip"
    STRIP_CMD="strip -x"
    ;;
  *)
    PLATFORM_FLAGS="-ffunction-sections -fdata-sections"
    LINK_GC="-Wl,--gc-sections"
    STRIP_CMD="strip --strip-all"
    ;;
esac

cd "$ROOT"

if [ ! -f "$LIB" ] || [ ! -x "$JANET_BIN" ]; then
  if [ ! -d "$SRC_DIR" ]; then
    mkdir -p "$BUILD_DIR"
    echo "fetching Janet $VERSION..."
    curl -fsSL "https://github.com/janet-lang/janet/archive/refs/tags/v$VERSION.tar.gz" \
      | tar xz -C "$BUILD_DIR"
  fi
  sed -i.bak 's|/\* #define JANET_NO_DOCSTRINGS \*/|#define JANET_NO_DOCSTRINGS|' "$SRC_DIR/src/conf/janetconf.h"
  sed -i.bak 's|/\* #define JANET_NO_SOURCEMAPS \*/|#define JANET_NO_SOURCEMAPS|' "$SRC_DIR/src/conf/janetconf.h"
  JOBS=$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)
  echo "building lean janet + libjanet..."
  make -C "$SRC_DIR" -j"$JOBS" CFLAGS="-Os $PLATFORM_FLAGS" build/janet build/libjanet.a >/dev/null
fi

python3 tools/embed.py

JOBS=$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)
make -C "$SRC_DIR" -j"$JOBS" CFLAGS="-Os $PLATFORM_FLAGS" build/janet_boot >/dev/null
rm -f "$SRC_DIR/build/c/janet.c"
make -C "$SRC_DIR" CFLAGS="-Os $PLATFORM_FLAGS" build/c/janet.c >/dev/null
python3 tools/patch_janet.py "$SRC_DIR"
rm -f "$SRC_DIR/build/janet.o" "$SRC_DIR/build/libjanet.a"
make -C "$SRC_DIR" -j"$JOBS" CFLAGS="-Os $PLATFORM_FLAGS" \
  build/janet build/libjanet.a >/dev/null
grep -q "ONTROP LIVE-FN PATCH" "$SRC_DIR/build/c/janet.c" || {
  printf 'error: amalgam was regenerated after patching\n' >&2
  exit 1
}

mkdir -p build
"$JANET_BIN" tools/make-image.janet

CC="${CC:-cc}"
"$CC" -Os -std=c99 $PLATFORM_FLAGS -I"$SRC_DIR/src/include" -I"$SRC_DIR/src/conf" -Ibuild -Ic \
  -c c/inflate.c -o build/inflate.o
"$CC" -Os -std=c99 $PLATFORM_FLAGS -I"$SRC_DIR/src/include" -I"$SRC_DIR/src/conf" -Ibuild -Ic \
  -c c/entry.c -o build/entry.o
"$CC" $PLATFORM_FLAGS $LINK_GC build/entry.o build/inflate.o "$LIB" -lm -lpthread -ldl -o build/ontrop
$STRIP_CMD build/ontrop 2>/dev/null || true

SIZE=$(wc -c < build/ontrop | tr -d ' ')
printf 'built %s (%s bytes)\n' "build/ontrop" "$SIZE"
# The desktop release limit. Embedded targets override this (they link a
# different libjanet and drop the terminal frontends), so the number lives in
# one variable instead of three copies of the same literal.
SIZE_LIMIT=${ONTROP_SIZE_LIMIT:-1048576}
if [ "$SIZE" -ge "$SIZE_LIMIT" ]; then
  printf 'error: binary size %s exceeds limit %s bytes (ONTROP_SIZE_LIMIT)\n' \
    "$SIZE" "$SIZE_LIMIT" >&2
  exit 1
fi

# Release gate: never ship an image with the builder's HOME baked in, and prove
# the image boots under a fresh HOME without touching the real one.
sh tools/check-image.sh build/ontrop
