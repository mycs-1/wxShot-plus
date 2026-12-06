#!/bin/bash
# 构建 wxShot.app（单模块全量 WMO -Osize 极小发布产物，支持 --universal / --sign / --dmg / --notarize / --mas）。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"

UNIVERSAL=0; SIGN="-"; DMG=0; NOTARIZE=0; MAS=0
while [ $# -gt 0 ]; do
  case "$1" in
    --universal) UNIVERSAL=1;;
    --sign) SIGN="$2"; shift;;
    --dmg) DMG=1;;
    --notarize) NOTARIZE=1;;
    --mas) MAS=1;;
    *) echo "未知参数: $1"; exit 2;;
  esac; shift
done

NAME="wxShot"
APP_NAME="wxShot+"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Sources/wxShot/App/Info.plist)"
SDK="$(xcrun --show-sdk-path)"
SWIFT_FILES=()
while IFS= read -r f; do SWIFT_FILES+=("$f"); done < <(find Sources/wxShot -name '*.swift' | sort)

COMMON_FLAGS=(
  -module-name "$NAME" -sdk "$SDK" -swift-version 5
  -Osize -whole-module-optimization -gnone
  -Xfrontend -disable-reflection-metadata
  -Xfrontend -conditional-runtime-records
  -Xfrontend -disable-async-frame-push-pop-metadata
  -Xfrontend -disable-generic-metadata-prespecialization
  -Xfrontend -internalize-at-link
  -Xllvm -enable-machine-outliner=always
  -Xlinker -dead_strip -Xlinker -x -Xlinker -S
  -Xlinker -no_function_starts -Xlinker -no_data_in_code_info
  -Xlinker -exported_symbol -Xlinker _main
  -framework AppKit -framework ScreenCaptureKit -framework Vision -framework CoreML
  -framework CoreImage -framework CoreText -framework ImageIO -framework NaturalLanguage
  -framework UniformTypeIdentifiers -framework Carbon
)
[ "$MAS" = 1 ] && COMMON_FLAGS+=(-DMAS)

OUT="dist"; [ "$MAS" = 1 ] && OUT="dist/mas"
APP="$OUT/$APP_NAME.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "▶ swiftc 单模块 WMO -Osize 构建"
if [ "$UNIVERSAL" = 1 ]; then
  swiftc "${SWIFT_FILES[@]}" "${COMMON_FLAGS[@]}" -target arm64-apple-macosx14.0 -o "$OUT/$NAME.arm64"
  swiftc "${SWIFT_FILES[@]}" "${COMMON_FLAGS[@]}" -target x86_64-apple-macosx14.0 -o "$OUT/$NAME.x86_64"
  lipo -create -output "$APP/Contents/MacOS/$NAME" "$OUT/$NAME.arm64" "$OUT/$NAME.x86_64"
  rm -f "$OUT/$NAME.arm64" "$OUT/$NAME.x86_64"
else
  ARCH="$(uname -m)"
  swiftc "${SWIFT_FILES[@]}" "${COMMON_FLAGS[@]}" -target "${ARCH}-apple-macosx14.0" -o "$APP/Contents/MacOS/$NAME"
fi
strip "$APP/Contents/MacOS/$NAME"

cp Sources/wxShot/App/Info.plist "$APP/Contents/Info.plist"
[ -n "${BUILD_NUMBER:-}" ] && /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
plutil -convert binary1 "$APP/Contents/Info.plist"

for lproj in Resources/*.lproj; do
  cp -R "$lproj" "$APP/Contents/Resources/"
done

echo "▶ 图标"
[ -f dist/AppIcon.icns ] || swift scripts/make_icon.swift "viewfinder" "messages" dist/AppIcon.icns
cp dist/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

echo "▶ 签名 ($SIGN)"
if [ "$SIGN" = "-" ]; then
  codesign --force --deep -s - "$APP"
elif [ "$MAS" = 1 ]; then
  codesign --force --deep --options runtime --entitlements scripts/mas.entitlements -s "$SIGN" "$APP"
else
  codesign --force --deep --options runtime --timestamp --entitlements scripts/entitlements.plist -s "$SIGN" "$APP"
fi
codesign --verify --deep --strict "$APP"
echo "   架构: $(lipo -archs "$APP/Contents/MacOS/$NAME")"

[ "$NOTARIZE" = 1 ] && { echo "▶ 公证并盖章 App"; scripts/notarize.sh "$APP"; }

if [ "$DMG" = 1 ]; then
  STAGE="$OUT/.dmg-stage"; rm -rf "$STAGE"; mkdir -p "$STAGE"; cp -R "$APP" "$STAGE/"; ln -s /Applications "$STAGE/Applications"
  DMG_PATH="$OUT/$APP_NAME.dmg"; rm -f "$DMG_PATH"
  hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -ov -format UDZO "$DMG_PATH" >/dev/null
  rm -rf "$STAGE"
  [ "$SIGN" != "-" ] && codesign --force --sign "$SIGN" --timestamp "$DMG_PATH"
  [ "$NOTARIZE" = 1 ] && { echo "▶ 公证并盖章 DMG"; scripts/notarize.sh "$DMG_PATH"; }
  echo "▶ DMG: $DMG_PATH ($(du -h "$DMG_PATH" | cut -f1))   版本 $VERSION"
fi
echo "✅ $APP ($(du -sh "$APP" | cut -f1))"
