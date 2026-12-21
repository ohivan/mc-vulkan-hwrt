#!/usr/bin/env bash
set -euo pipefail

VERSION="${1:-0.1.0}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_JAR="${2:-$ROOT_DIR/hwrt-patcher/build/libs/mc-vulkan-hwrt-patcher-${VERSION}.jar}"

BUILD_ROOT="$ROOT_DIR/hwrt-patcher/build/mod"
STUBS_BUILD="$BUILD_ROOT/stubs-classes"
CLASSES_DIR="$BUILD_ROOT/classes"
STAGE_DIR="$BUILD_ROOT/jar-stage"

rm -rf "$BUILD_ROOT"
mkdir -p "$STUBS_BUILD" "$CLASSES_DIR" "$STAGE_DIR/hwrt-assets/shaders/lib/hwrt" "$STAGE_DIR/hwrt-assets/recipes"

javac --release 25 -d "$STUBS_BUILD" $(find "$ROOT_DIR/hwrt-patcher/fabric-stubs" -name '*.java')
javac --release 25 -Xlint:all -cp "$STUBS_BUILD" -d "$CLASSES_DIR" $(find "$ROOT_DIR/hwrt-patcher/src" -name '*.java')

cp -R "$CLASSES_DIR"/. "$STAGE_DIR"/
cp "$ROOT_DIR/hwrt-patcher/resources/fabric.mod.json" "$STAGE_DIR"/
[ -f "$ROOT_DIR/LICENSE" ] && cp "$ROOT_DIR/LICENSE" "$STAGE_DIR"/
cp -R "$ROOT_DIR/hwrt-pack/shaders/lib/hwrt"/. "$STAGE_DIR/hwrt-assets/shaders/lib/hwrt"/
cp "$ROOT_DIR/hwrt-patcher/recipes/"*.recipe "$STAGE_DIR/hwrt-assets/recipes"/

(cd "$STAGE_DIR/hwrt-assets" && find . -type f | sed 's|^\./||' | sort > manifest.txt)

mkdir -p "$(dirname "$OUT_JAR")"
printf 'Manifest-Version: 1.0\nMain-Class: com.mcvulkanhwrt.patcher.HwrtPatcher\n' > "$BUILD_ROOT/MANIFEST.MF"
jar --create --file "$OUT_JAR" --manifest "$BUILD_ROOT/MANIFEST.MF" -C "$STAGE_DIR" .

echo "Built Fabric patcher mod jar: $OUT_JAR"
