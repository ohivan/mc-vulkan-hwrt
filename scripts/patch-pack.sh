#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -lt 1 ]; then
  echo "Usage: $0 <input-complementary-or-ep-pack.zip-or-dir> [output-dir-or-zip]"
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
INPUT_PACK="$1"
OUTPUT_PATH="${2:-$ROOT_DIR/workspace/patched-complementary-hwrt}"

SRC_FILE="$ROOT_DIR/hwrt-patcher/src/com/mcvulkanhwrt/patcher/HwrtPatcher.java"
BUILD_DIR="$ROOT_DIR/hwrt-patcher/build"
CLASS_FILE="$BUILD_DIR/com/mcvulkanhwrt/patcher/HwrtPatcher.class"

if [ ! -f "$CLASS_FILE" ] || [ "$SRC_FILE" -nt "$CLASS_FILE" ]; then
  echo "Compiling HwrtPatcher.java..."
  mkdir -p "$BUILD_DIR"
  javac --release 25 -d "$BUILD_DIR" "$SRC_FILE"
fi

exec java -cp "$BUILD_DIR" com.mcvulkanhwrt.patcher.HwrtPatcher \
  --input "$INPUT_PACK" \
  --shaders "$ROOT_DIR/hwrt-pack/shaders" \
  --recipes "$ROOT_DIR/hwrt-patcher/recipes" \
  --output "$OUTPUT_PATH"
