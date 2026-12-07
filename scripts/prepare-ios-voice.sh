#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cache="$root/.build/ios-voice"
mkdir -p "$cache" "$root/.build/voice-cache"

fetch() {
    local url="$1" dest="$2" digest="$3" tmp
    if [[ -f "$dest" && "$(shasum -a 256 "$dest" | cut -d' ' -f1)" == "$digest" ]]; then return; fi
    tmp="$(mktemp "$cache/download.XXXXXXXX")"
    if ! curl --fail --location --retry 3 --silent --show-error "$url" -o "$tmp" ||
        [[ "$(shasum -a 256 "$tmp" | cut -d' ' -f1)" != "$digest" ]]; then
        rm -f "$tmp"
        echo "Unable to verify voice resource: $url" >&2
        exit 1
    fi
    mv -f "$tmp" "$dest"
}

framework=sherpa-onnx-v2.0.3-ios-shared-onnxruntime-static.xcframework.zip
fetch "https://github.com/k2-fsa/sherpa-onnx/releases/download/xcframework/$framework" "$cache/sherpa.zip" 6e35088e42c7ccbacea6377d198cca5e0e05262b11f17c9225af445a5bbb5c5e
unzip -oq "$cache/sherpa.zip" -d "$cache"
# The pinned release ships ad-hoc signed framework slices. Its file checks read
# the type and length of the ONNX resources bundled with the app.
for slice in "$cache"/SherpaOnnxC.xcframework/*/SherpaOnnxC.framework; do
    cp "$root/Packaging/Voice/PrivacyInfo.xcprivacy" "$slice/PrivacyInfo.xcprivacy"
    codesign --force --sign - "$slice"
done
fetch https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx "$root/.build/voice-cache/campplus.onnx" 53cab20ba8f2eb2f6e2d89ecc18e88ef3222169b61b4419cbc13666744a4574b

# Bundle the streaming Chinese-English transducer so mixed speech works offline.
archive=sherpa-onnx-x-asr-480ms-streaming-zipformer-transducer-zh-en-punct-int8-2026-06-05
model="$cache/PhoneBilingual"
mkdir -p "$model"
fetch "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/$archive.tar.bz2" "$cache/$archive.tar.bz2" fa5f63d618e5a01526e275a358bb7772e403f84808a4769fba52cffd8160bf74
tar -xjf "$cache/$archive.tar.bz2" -C "$model" --strip-components 1 \
    "$archive/encoder.int8.onnx" "$archive/decoder.onnx" "$archive/joiner.int8.onnx" "$archive/tokens.txt"
cp "$root/Packaging/Voice/LICENSE-sherpa-onnx.txt" "$model/LICENSE.txt"
cp "$root/iOS/Audio/Mandarin-NOTICE.txt" "$model/NOTICE.txt"
