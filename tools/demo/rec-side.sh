#!/bin/sh

set -eu

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
TMP_H="/tmp/ontrop-rec-side"
WORK="$TMP_H/work"
CAST="${1:-$ROOT/docs/side.cast}"

rm -rf "$TMP_H"
mkdir -p "$TMP_H/.ontrop/mods" "$TMP_H/.ontrop/sessions" "$WORK" "$(dirname "$CAST")"
if [ -f "$HOME/.ontrop/config.janet" ]; then
  cp "$HOME/.ontrop/config.janet" "$TMP_H/.ontrop/config.janet"
fi
trap 'rm -rf "$TMP_H"' EXIT HUP INT TERM

cat <<'EOF'
=== Recording ontrop /side demo (92x24, clean temp workspace) ===
Suggested natural flow:
  1. /side                                    (shows it doesn't exist yet)
  2. Ask ontrop to add /side in your own words
  3. /side <any quick question>               (test it live, no restart)
  4. /rollback side   (optional)  ->  /quit   (stops recording)

Press ENTER to start recording...
EOF
read -r _

asciinema rec \
  -f asciicast-v2 \
  --overwrite \
  --window-size 92x24 \
  -c "cd $WORK && HOME=$TMP_H ONTROP_MODS_DIR=$TMP_H/.ontrop/mods ONTROP_SESSION_DIR=$TMP_H/.ontrop/sessions ontrop --effort low --no-setup" \
  "$CAST"

echo ""
echo "Saved raw cast: $CAST"
echo "Run: python3 tools/demo/cast2gif.py $CAST docs/demo-evolve.gif"
