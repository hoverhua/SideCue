#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
lite=false
disk_image=false
for flag in "$@"; do
  case "$flag" in
    --lite) lite=true ;;
    --dmg) disk_image=true ;;
    *) echo "Usage: $0 [--lite] [--dmg]" >&2; exit 2 ;;
  esac
done
build_args=(-c release --arch arm64 --arch x86_64)
swift build "${build_args[@]}"
bin=$(swift build "${build_args[@]}" --show-bin-path)
architectures=$(lipo -archs "$bin/SideCue")
for required_arch in arm64 x86_64; do
  if [[ " $architectures " != *" $required_arch "* ]]; then
    echo "Missing $required_arch in $bin/SideCue" >&2
    exit 1
  fi
done
mkdir -p dist .build
stage=$(mktemp -d "$PWD/.build/package.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/SideCue.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/SideCue" "$app/Contents/MacOS/"
cp Packaging/Info.plist "$app/Contents/"
cp Packaging/SideCue.icns "$app/Contents/Resources/"
if [[ "$lite" == false ]]; then
  bash scripts/prepare-voice.sh "$app"
fi
identity="${CODESIGN_IDENTITY:--}"
if [[ -d "$app/Contents/Frameworks" ]]; then
  find "$app/Contents/Frameworks" -type f \( -name '*.dylib' -o -perm -111 \) -print0 |
    while IFS= read -r -d '' executable; do
      if file -b "$executable" | grep -q 'Mach-O'; then
        codesign --force --sign "$identity" --timestamp=none "$executable"
      fi
    done
fi
codesign --force --sign "$identity" --timestamp=none "$app"
codesign --verify --strict --deep "$app"
if [[ "$disk_image" == true ]]; then
  mkdir "$stage/installer"
  ditto "$app" "$stage/installer/SideCue.app"
  ln -s /Applications "$stage/installer/Applications"
  hdiutil create -quiet -fs HFS+ -format UDZO -volname "SideCue 言伴" -srcfolder "$stage/installer" "$stage/SideCue-macOS.dmg"
  hdiutil verify -quiet "$stage/SideCue-macOS.dmg"
fi
# Stage the complete, verified bundle before replacing any previous local build.
if [[ -e dist/SideCue.app ]]; then mv dist/SideCue.app "$stage/previous.app"; fi
if ! mv "$app" dist/SideCue.app; then
  if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" dist/SideCue.app; fi
  exit 1
fi
echo "Built $PWD/dist/SideCue.app"
if [[ "$disk_image" == true ]]; then
  mv -f "$stage/SideCue-macOS.dmg" dist/SideCue-macOS.dmg
  echo "Built $PWD/dist/SideCue-macOS.dmg"
fi
