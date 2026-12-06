#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

swift build --build-system native
BIN="$(swift build --build-system native --show-bin-path)"
OBJ_DIR="$BIN/wxShot.build"

LINK_LIST="$BIN/wxShot.product/Objects.LinkFileList"
OBJS=()
while IFS= read -r raw; do
  f="$(printf '%s' "$raw" | sed -e "s/^['\"]//" -e "s/['\"]$//")"
  [ -f "$f" ] || continue
  case "$(basename "$f")" in
    main.swift.o) continue ;;
  esac
  OBJS+=("$f")
done < "$LINK_LIST"

OUT_BIN="$BIN/OverlayTranslationTestRunner"
swiftc \
  -I "$BIN/Modules" \
  -I "$BIN" \
  -parse-as-library \
  Tests/OverlayTranslationTests/OverlayTranslationTests.swift \
  "${OBJS[@]}" \
  -framework AppKit \
  -framework ScreenCaptureKit \
  -framework Vision \
  -framework VisionKit \
  -framework CoreML \
  -framework CoreImage \
  -framework CoreText \
  -framework ImageIO \
  -framework UniformTypeIdentifiers \
  -framework Carbon \
  -framework NaturalLanguage \
  -o "$OUT_BIN"

"$OUT_BIN"
