#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")" && pwd -P)"
destination="${1:-$project}"
mkdir -p -- "$destination"
destination="$(cd "$destination" && pwd -P)"
scratch="$(mktemp -d)"
cleanup() {
    # The compiler intermediates live in a temp directory created by this invocation.
    /usr/bin/find "$scratch" -depth -delete
}
trap cleanup EXIT

name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$project/Info.plist").app"
bundle="$scratch/$name"
mkdir -p -- "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
iconset="$scratch/AppIcon.iconset"
mkdir -p -- "$iconset"
for points in 16 32 128 256 512; do
    sips -z "$points" "$points" "$project/Assets/AppIcon.png" --out "$iconset/icon_${points}x${points}.png" >/dev/null
    pixels=$((points * 2))
    sips -z "$pixels" "$pixels" "$project/Assets/AppIcon.png" --out "$iconset/icon_${points}x${points}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$bundle/Contents/Resources/AppIcon.icns"
cp "$project/Info.plist" "$bundle/Contents/Info.plist"
cp "$project/ThirdParty/PermissionFlow-LICENSE.txt" "$bundle/Contents/Resources/"
for arch in arm64 x86_64; do
    target="$arch-apple-macos13.0"
    xcrun clang -O2 -Werror -Wall -Wextra -target "$target" \
        -c "$project/Sources/Trackpad.c" -o "$scratch/trackpad-$arch.o"
    xcrun swiftc -O -swift-version 5 -target "$target" \
        -framework IOKit \
        -import-objc-header "$project/Sources/Trackpad.h" "$project"/Sources/*.swift \
        "$scratch/trackpad-$arch.o" -o "$scratch/gestures-$arch"
done
binary="$bundle/Contents/MacOS/FourFingerGestures"
xcrun lipo -create "$scratch/gestures-arm64" "$scratch/gestures-x86_64" -output "$binary"
codesign --force --sign "${GESTURES_SIGNING_IDENTITY:--}" "$bundle"
codesign --verify --strict "$bundle"
"$binary" --self-test

if [[ -e "$destination/$name" || -L "$destination/$name" ]]; then
    backup="$(mktemp -d "$destination/previous-build.XXXXXX")"
    mv -- "$destination/$name" "$backup/$name"
fi
ditto "$bundle" "$destination/$name"
codesign --verify --strict "$destination/$name"
echo "已生成 $destination/$name"
