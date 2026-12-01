#!/bin/sh
# ontrop installer (macOS)
#
#   curl -fsSL https://raw.githubusercontent.com/QiuYi111/ontrop/main/install.sh | sh
#
# Options (pass after `sh -s --`):
#   --prefix DIR        install into DIR/bin (default: ~/.local/bin)
#   --version TAG       install a specific release tag (default: latest)
#   --no-modify-path    never edit shell rc files
#   --mirror MODE       auto | jsdelivr | github (default: auto)
#
# Environment equivalents: ONTROP_PREFIX, ONTROP_VERSION, ONTROP_MODIFY_PATH=0,
# ONTROP_MIRROR
set -eu

REPO="QiuYi111/ontrop"
BIN="ontrop"
PREFIX="${ONTROP_PREFIX:-$HOME/.local}"
VERSION="${ONTROP_VERSION:-}"
MODIFY_PATH="${ONTROP_MODIFY_PATH:-1}"
MIRROR="${ONTROP_MIRROR:-auto}"
TMP=""

say() { printf '%s\n' "$*"; }
die() { printf 'ontrop installer: %s\n' "$*" >&2; exit 1; }
cleanup() { [ -n "$TMP" ] && rm -rf "$TMP"; }
trap cleanup EXIT HUP INT TERM

while [ $# -gt 0 ]; do
  case "$1" in
    --prefix) [ $# -ge 2 ] || die "--prefix needs a directory"; PREFIX=$2; shift 2 ;;
    --version) [ $# -ge 2 ] || die "--version needs a tag"; VERSION=$2; shift 2 ;;
    --no-modify-path) MODIFY_PATH=0; shift ;;
    --mirror) [ $# -ge 2 ] || die "--mirror needs a mode"; MIRROR=$2; shift 2 ;;
    -h|--help)
      say "usage: install.sh [--prefix DIR] [--version TAG] [--no-modify-path] [--mirror auto|jsdelivr|github]"
      exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
done

[ "$(uname -s)" = "Darwin" ] || die "prebuilt binaries are macOS-only; build from source: https://github.com/$REPO"

case "$(uname -m)" in
  arm64|aarch64) ARCH=arm64 ;;
  x86_64|amd64) ARCH=x86_64 ;;
  *) die "unsupported architecture: $(uname -m)" ;;
esac

resolve_latest() {
  # API first: the /releases/latest redirect can be cached by a CDN for minutes
  tag=$(curl -fsSL -H 'Cache-Control: no-cache' \
          "https://api.github.com/repos/$REPO/releases/latest?cb=$(date +%s)" 2>/dev/null \
        | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
        | head -n 1)
  case "$tag" in
    v[0-9]*) printf '%s\n' "$tag"; return 0 ;;
  esac
  # fallback: GET + redirect (no API rate limit)
  tag=$(curl -fsSL -o /dev/null -w '%{url_effective}' \
          "https://github.com/$REPO/releases/latest?cb=$(date +%s)" 2>/dev/null \
        | sed -n 's#.*/tag/##p')
  case "$tag" in
    v[0-9]*) printf '%s\n' "$tag"; return 0 ;;
  esac
  return 1
}

if [ -z "$VERSION" ]; then
  VERSION=$(resolve_latest) || die "could not resolve the latest release; set ONTROP_VERSION=v0.4.2"
fi
case "$VERSION" in
  v[0-9]*) ;;
  [0-9]*) VERSION="v$VERSION" ;;
  *) die "invalid version: $VERSION (expected v0.4.2 or 0.3.0)" ;;
esac
VER=${VERSION#v}
ASSET="ontrop-$VER-macos-$ARCH.tar.gz"
BASE="https://github.com/$REPO/releases/download/$VERSION"
CDN="https://cdn.jsdelivr.net/gh/QiuYi111/ontrop-dist@$VERSION"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/ontrop-install.XXXXXX") || die "cannot create a temp directory"

download_from() {
  base=$1
  label=$2
  say "downloading ontrop $VER ($ARCH, $label)..."
  rm -f "$TMP/$ASSET" "$TMP/SHA256SUMS"
  curl -fsSL --max-time 90 "$base/$ASSET" -o "$TMP/$ASSET" || return 1
  curl -fsSL --max-time 30 "$base/SHA256SUMS" -o "$TMP/SHA256SUMS" || return 1
  ( cd "$TMP" && grep " $ASSET\$" SHA256SUMS | shasum -a 256 -c - >/dev/null ) || return 1
  return 0
}

case "$MIRROR" in
  github) download_from "$BASE" github || die "download failed: $BASE/$ASSET" ;;
  jsdelivr) download_from "$CDN" jsdelivr || die "download failed: $CDN/$ASSET" ;;
  auto)
    download_from "$CDN" jsdelivr || download_from "$BASE" github \
      || die "download failed from both jsDelivr and GitHub"
    ;;
  *) die "unknown mirror: $MIRROR (use auto, jsdelivr or github)" ;;
esac

tar -xzf "$TMP/$ASSET" -C "$TMP"
SRC="$TMP/ontrop-$VER-macos-$ARCH/$BIN"
[ -f "$SRC" ] || die "archive did not contain $BIN"

mkdir -p "$PREFIX/bin"
install -m 755 "$SRC" "$PREFIX/bin/$BIN"
xattr -d com.apple.quarantine "$PREFIX/bin/$BIN" 2>/dev/null || true
if [ -d "$TMP/ontrop-$VER-macos-$ARCH/src" ]; then
  mkdir -p "$PREFIX/share/ontrop"
  rm -rf "$PREFIX/share/ontrop/src"
  cp -R "$TMP/ontrop-$VER-macos-$ARCH/src" "$PREFIX/share/ontrop/src"
fi

BINPATH="$PREFIX/bin/$BIN"
say ""
say "installed: $BINPATH"
"$BINPATH" --version

# A Homebrew or older install earlier in PATH would shadow this one.
BREW_BIN=""
if command -v brew >/dev/null 2>&1; then
  BREW_BIN="$(brew --prefix 2>/dev/null)/bin/$BIN"
fi
for other in $(which -a "$BIN" 2>/dev/null || true); do
  if [ "$other" != "$BINPATH" ]; then
    say ""
    say "note: $other is also on PATH and may shadow this install."
    say "      remove it, or put $PREFIX/bin first in PATH."
    break
  fi
done
if [ -n "$BREW_BIN" ] && [ -x "$BREW_BIN" ] && [ "$BREW_BIN" != "$BINPATH" ]; then
  say "note: Homebrew has $BREW_BIN; use one install method (brew install QiuYi111/tap/ontrop)."
fi

case ":$PATH:" in
  *":$PREFIX/bin:"*) ON_PATH=1 ;;
  *) ON_PATH=0 ;;
esac

if [ "$ON_PATH" = 1 ]; then
  say ""
  say "run: $BIN"
  exit 0
fi

LINE="export PATH=\"$PREFIX/bin:\$PATH\""
UPDATED=""
CHANGED=0
if [ "$MODIFY_PATH" = 1 ]; then
  for RC in "$HOME/.zshrc" "$HOME/.bash_profile" "$HOME/.bashrc" "$HOME/.profile"; do
    [ -f "$RC" ] || continue
    if ! grep -qF "$PREFIX/bin" "$RC"; then
      printf '\n# ontrop\n%s\n' "$LINE" >> "$RC"
      CHANGED=1
    fi
    UPDATED="$UPDATED $RC"
  done
fi

say ""
say "add this to your shell, or open a new terminal:"
say "  $LINE"
if [ "$MODIFY_PATH" = 1 ] && [ -n "${UPDATED:-}" ]; then
  say ""
  if [ "$CHANGED" = 1 ]; then
    say "PATH updated in:$UPDATED"
  else
    say "PATH already configured in:$UPDATED"
  fi
  say "then run: source ~/.zshrc  (or open a new tab) && ontrop"
else
  say ""
  say "then run: ontrop"
fi
