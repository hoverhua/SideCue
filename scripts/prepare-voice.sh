#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cache="$root/.build/voice-cache"
runtime="$cache/runtime"
mkdir -p "$runtime"

fetch() {
    local url="$1" file="$2" digest="$3" partial
    if [[ -f "$file" ]] && [[ "$(shasum -a 256 "$file" | cut -d' ' -f1)" == "$digest" ]]; then return; fi
    partial="$(mktemp "$cache/incoming.XXXXXXXX")"
    if ! curl --fail --location --retry 3 "$url" -o "$partial" || [[ "$(shasum -a 256 "$partial" | cut -d' ' -f1)" != "$digest" ]]; then
        rm -f "$partial"
        echo "Voice dependency download or digest verification failed: $url" >&2
        exit 1
    fi
    mv "$partial" "$file"
}

release=sherpa-onnx-v2.0.3-osx-universal2-shared-no-tts-lib
fetch "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.3/$release.tar.bz2" "$cache/sherpa.tar.bz2" 749acfadb36f044c5bb4fb11903a7fde2f8468cb3c183a05bb881326982d3af7
fetch https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/v2.0.3/sherpa-onnx/c-api/c-api.h "$cache/c-api.h" 1f738de63a206328253ff471edda96b011fa1bd6f2a028f82967a7761abc2edd
fetch https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx "$cache/campplus.onnx" 53cab20ba8f2eb2f6e2d89ecc18e88ef3222169b61b4419cbc13666744a4574b
tar -xjf "$cache/sherpa.tar.bz2" -C "$cache"
cp "$cache/$release/lib/libonnxruntime.dylib" "$cache/$release/lib/libsherpa-onnx-c-api.dylib" "$runtime/"
clang -Wall -Werror -O2 -dynamiclib -arch arm64 -arch x86_64 -mmacosx-version-min=14.0 \
    -I"$cache" "$root/Packaging/Voice/voice.c" -L"$runtime" -lsherpa-onnx-c-api \
    -Wl,-rpath,@loader_path -Wl,-install_name,@rpath/libsidecue-voice.dylib -o "$runtime/libsidecue-voice.dylib"
for file in "$runtime/"*.dylib; do codesign -f -s - "$file"; done

if [[ $# -gt 0 ]]; then
    app="$1"
    mkdir -p "$app/Contents/Frameworks/Voice" "$app/Contents/Resources/Voice/Notices"
    cp "$runtime/"*.dylib "$app/Contents/Frameworks/Voice/"
    cp "$cache/campplus.onnx" "$app/Contents/Resources/Voice/"
    cp "$root/Packaging/Voice/"*.txt "$app/Contents/Resources/Voice/Notices/"
fi
