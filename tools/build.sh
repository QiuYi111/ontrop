#!/bin/sh
# tools/build.sh -- build the single-file ontrop binary.
#
# jpm's default build links the system Janet, whose core image carries every
# docstring and source map. That costs ~180 KB. We build a lean static Janet
# (same version, JANET_NO_DOCSTRINGS + JANET_NO_SOURCEMAPS, -Os) once into
# .build/, then relink the image jpm generates against it. Result: ~840 KB.
#
# Requires: janet, jpm, a C compiler, curl + tar (first run only).
# Override the Janet checkout with JANET_SRC=/path/to/janet-1.43.1.
set -eu
VERSION=1.43.1
ROOT=$(cd "$(dirname "$0")/.." && pwd)
BUILD_DIR="$ROOT/.build"
SRC_DIR="${JANET_SRC:-$BUILD_DIR/janet-$VERSION}"
LIB="$SRC_DIR/build/libjanet.a"
case "$(uname -s)" in
  Darwin) PLATFORM_FLAGS="-mmacosx-version-min=11.0" ;;
  *) PLATFORM_FLAGS="" ;;
esac

cd "$ROOT"
janet tools/embed.janet

if [ ! -f "$LIB" ]; then
  if [ ! -d "$SRC_DIR" ]; then
    mkdir -p "$BUILD_DIR"
    echo "fetching Janet $VERSION..."
    curl -fsSL "https://github.com/janet-lang/janet/archive/refs/tags/v$VERSION.tar.gz" \
      | tar xz -C "$BUILD_DIR"
  fi
  sed -i.bak 's|/\* #define JANET_NO_DOCSTRINGS \*/|#define JANET_NO_DOCSTRINGS|' "$SRC_DIR/src/conf/janetconf.h"
  sed -i.bak 's|/\* #define JANET_NO_SOURCEMAPS \*/|#define JANET_NO_SOURCEMAPS|' "$SRC_DIR/src/conf/janetconf.h"
  JOBS=$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)
  echo "building lean libjanet..."
  make -C "$SRC_DIR" -j"$JOBS" CFLAGS="-Os $PLATFORM_FLAGS" >/dev/null
fi

touch src/main.janet   # jpm caches the image on the entry mtime
jpm build

CC="${CC:-cc}"
"$CC" -Os $PLATFORM_FLAGS -I"$SRC_DIR/src/include" -I"$SRC_DIR/src/conf" \
  -c build/ontrop.c -o build/ontrop.o
"$CC" $PLATFORM_FLAGS build/ontrop.o "$LIB" -lm -lpthread -ldl -o build/ontrop
strip -x build/ontrop 2>/dev/null || true
printf 'built %s (%s bytes)\n' "build/ontrop" "$(wc -c < build/ontrop | tr -d ' ')"
