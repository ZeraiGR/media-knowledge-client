#!/usr/bin/env bash
# Add an optional worker without requiring macOS 13.3 for the main application.
set -euo pipefail
app=${1:?Expected staged app bundle}
work=${2:?Expected temporary build directory}
[[ -d "$app/Contents/MacOS" && -d "$work" ]]
base=$(cd "$(dirname "$0")" && pwd)
archive="$work/whisper.zip"
if [[ ! -f "$archive" ]]; then
  curl -fsSL --retry 2 --max-time 180 \
    https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-b5907-xcframework.zip -o "$archive"
fi
echo "2482ad38f3c8f25a0521d284c9ad3e5838aaa812f57c936f32624b9b7b1bc36c  $archive" | shasum -a 256 -c -
ditto -x -k "$archive" "$work/sdk"
sdk="$work/sdk/build-apple/whisper.xcframework/macos-arm64_x86_64"
framework="$app/Contents/Frameworks/whisper.framework"
ditto "$sdk/whisper.framework" "$framework"
cp "$base"/license-* "$app/Contents/Resources/"
codesign --force --sign - "$framework"
for arch in arm64 x86_64; do
  swiftc -O -target "$arch-apple-macosx13.3" -F "$sdk" -framework whisper \
    -Xlinker -rpath -Xlinker '@executable_path/../Frameworks' \
    "$base/Recognition.swift" "$base/Worker.swift" -o "$work/speech-$arch"
done
tool="$app/Contents/MacOS/MediaSpeech"
lipo -create "$work/speech-arm64" "$work/speech-x86_64" -output "$tool"
codesign --force --sign - --entitlements "$base/inherit.plist" "$tool"
codesign --force --sign - --entitlements "$base/../../../macos/Runner/Release.entitlements" "$app"
codesign --verify --deep --strict "$app"
