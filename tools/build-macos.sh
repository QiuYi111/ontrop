#!/bin/sh
# tools/build-macos.sh -- build macOS release artifacts for ontrop.
#
# Produces:
#   build/ontrop-arm64, build/ontrop-x86_64, build/ontrop (universal)
#   dist/ontrop-<version>-macos-{arm64,x86_64,universal}.tar.gz
#   dist/SHA256SUMS
#
# Uses a lean Janet static library (no docstrings/sourcemaps, -Os) built from
# the pinned Janet source, with an explicit macOS 11.0 deployment target so the
# release runs on Big Sur and later.
set -eu
VERSION="${VERSION:-0.6.7}"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
BUILD="$ROOT/.build"
JANET_VERSION=1.43.1
SRC="$BUILD/janet-$JANET_VERSION"
XSRC="$BUILD/janet-$JANET_VERSION-x86_64"
FLAGS="-Os -mmacosx-version-min=11.0"
JOBS=$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)

cd "$ROOT"

if [ ! -d "$SRC" ]; then
  mkdir -p "$BUILD"
  echo "fetching Janet $JANET_VERSION..."
  curl -fsSL "https://github.com/janet-lang/janet/archive/refs/tags/v$JANET_VERSION.tar.gz" \
    | tar xz -C "$BUILD"
  sed -i.bak 's|/\* #define JANET_NO_DOCSTRINGS \*/|#define JANET_NO_DOCSTRINGS|' "$SRC/src/conf/janetconf.h"
  sed -i.bak 's|/\* #define JANET_NO_SOURCEMAPS \*/|#define JANET_NO_SOURCEMAPS|' "$SRC/src/conf/janetconf.h"
fi

if [ ! -f "$BUILD/libjanet-arm64.a" ] || [ ! -x "$SRC/build/janet" ]; then
  echo "building arm64 janet + libjanet..."
  (cd "$SRC" && make clean >/dev/null && \
     make -j"$JOBS" build/janet build/libjanet.a CFLAGS="$FLAGS" >/dev/null)
  cp "$SRC/build/libjanet.a" "$BUILD/libjanet-arm64.a"
fi

if [ ! -f "$BUILD/libjanet-x86_64.a" ]; then
  echo "building x86_64 libjanet..."
  if [ ! -d "$XSRC" ]; then
    mkdir -p "$XSRC"
    (cd "$SRC" && tar cf - --exclude=build .) | (cd "$XSRC" && tar xf -)
  fi
  (cd "$XSRC" && make clean >/dev/null && \
     make -j"$JOBS" build/libjanet.a CFLAGS="$FLAGS -arch x86_64" >/dev/null)
  cp "$XSRC/build/libjanet.a" "$BUILD/libjanet-x86_64.a"
fi

python3 tools/embed.py
mkdir -p build
"$SRC/build/janet" tools/make-image.janet

CC="${CC:-cc}"
for arch in arm64 x86_64; do
  echo "linking $arch..."
  "$CC" -Os -std=c99 $FLAGS -arch "$arch" -I"$SRC/src/include" -I"$SRC/src/conf" -Ibuild -Ic \
    -c c/inflate.c -o "build/inflate-$arch.o"
  "$CC" -Os -std=c99 $FLAGS -arch "$arch" -I"$SRC/src/include" -I"$SRC/src/conf" -Ibuild -Ic \
    -c c/entry.c -o "build/entry-$arch.o"
  "$CC" -arch "$arch" $FLAGS "build/entry-$arch.o" "build/inflate-$arch.o" "$BUILD/libjanet-$arch.a" \
    -lm -lpthread -ldl -o "build/ontrop-$arch"
  strip -x "build/ontrop-$arch"
done

ARM_SIZE=$(wc -c < build/ontrop-arm64 | tr -d ' ')
printf 'built build/ontrop-arm64 (%s bytes)\n' "$ARM_SIZE"
if [ "$ARM_SIZE" -ge 1048576 ]; then
  printf 'error: arm64 binary size %s exceeds 1 MB (1048576 bytes)\n' "$ARM_SIZE" >&2
  exit 1
fi

lipo -create build/ontrop-arm64 build/ontrop-x86_64 -output build/ontrop

rm -rf dist
mkdir -p dist
for variant in arm64 x86_64 universal; do
  dir="dist/ontrop-$VERSION-macos-$variant"
  mkdir -p "$dir"
  case "$variant" in
    arm64) cp build/ontrop-arm64 "$dir/ontrop" ;;
    x86_64) cp build/ontrop-x86_64 "$dir/ontrop" ;;
    universal) cp build/ontrop "$dir/ontrop" ;;
  esac
  cp README.md LICENSE NOTICE "$dir/"
  tar -czf "dist/$(basename "$dir").tar.gz" -C dist "$(basename "$dir")"
done

(cd dist && shasum -a 256 *.tar.gz > SHA256SUMS)

printf '\nartifacts:\n'
ls -lh dist | tail -n +2
