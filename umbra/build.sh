#!/bin/zsh
# Build Umbra.app + Umbra.dmg from scratch. Needs only the Xcode Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")"

# With Command Line Tools alone, SDKs newer than 26.x expand SwiftUI's @State through a macro
# plugin that only ships inside Xcode, so build against the newest 26.x SDK when Xcode is absent.
SDK_ARGS=()
SDK_FLAG=()
if [[ "$(xcode-select -p 2>/dev/null)" != *.app/* ]]; then
    SDK=$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX26*.sdk(N) | sort -V | tail -1)
    if [[ -n "$SDK" ]]; then
        SDK_ARGS=(--sdk "$SDK")
        SDK_FLAG=(-sdk "$SDK")
        echo "==> Using SDK $SDK"
    fi
fi

echo "==> Building Swift binary (release)"
swift build -c release "${SDK_ARGS[@]}"
BIN="$(swift build -c release "${SDK_ARGS[@]}" --show-bin-path)/Umbra"

# Add an Intel slice when the toolchain can cross-compile, so the app runs on any Mac.
mkdir -p build
EXE="build/Umbra-bin"
cp "$BIN" "$EXE"
OTHER=$([[ "$(uname -m)" == arm64 ]] && echo x86_64 || echo arm64)
if swift build -c release "${SDK_ARGS[@]}" --triple "$OTHER-apple-macosx15.0" --scratch-path ".build-$OTHER" >/dev/null 2>&1; then
    OTHER_BIN="$(swift build -c release "${SDK_ARGS[@]}" --triple "$OTHER-apple-macosx15.0" --scratch-path ".build-$OTHER" --show-bin-path)/Umbra"
    lipo -create "$BIN" "$OTHER_BIN" -output "$EXE"
    echo "    universal binary: $(lipo -archs "$EXE")"
else
    echo "    ($OTHER slice unavailable; building for $(uname -m) only)"
fi

echo "==> Generating app icon"
swiftc -O "${SDK_FLAG[@]}" Support/make_icon.swift -o build/make_icon
rm -rf build/AppIcon.iconset
build/make_icon build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns

echo "==> Assembling Umbra.app"
APP="build/Umbra.app"
rm -rf "$APP" build/dmg-stage
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$EXE" "$APP/Contents/MacOS/Umbra"
cp Support/Info.plist "$APP/Contents/Info.plist"
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> Codesigning (ad-hoc)"
codesign --force --deep --sign - "$APP"
codesign --verify --verbose=2 "$APP"

echo "==> Building DMG"
STAGE="build/dmg-stage"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f build/Umbra.dmg
hdiutil create -volname "Umbra" -srcfolder "$STAGE" -ov -format UDZO -quiet build/Umbra.dmg
rm -rf "$STAGE" "$EXE"

echo "==> Done: $(pwd)/build/Umbra.dmg"
