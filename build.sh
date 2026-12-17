#!/bin/zsh
# Builds with all output on $VELORA_BUILD (default: RAM disk if mounted, else ./.build).
#   ./build.sh test | mac | ios | run
set -e
cd "$(dirname "$0")"
if [[ -z "$VELORA_BUILD" ]]; then
  [[ -d /Volumes/VeloraBuild ]] && VELORA_BUILD=/Volumes/VeloraBuild || VELORA_BUILD="$PWD/.build"
fi
mkdir -p "$VELORA_BUILD/tmp"
export TMPDIR="$VELORA_BUILD/tmp/" CLANG_MODULE_CACHE_PATH="$VELORA_BUILD/modcache"
xc() { xcodebuild -project Velora.xcodeproj -scheme Velora -derivedDataPath "$VELORA_BUILD/dd" \
  COMPILER_INDEX_STORE_ENABLE=NO DEBUG_INFORMATION_FORMAT=dwarf MODULE_CACHE_DIR="$VELORA_BUILD/modcache" "$@"; }
case "${1:-test}" in
  test) shift || true; swift test --package-path VeloraKit --scratch-path "$VELORA_BUILD/spm" -debug-info-format none "$@" ;;
  mac)  xc -destination 'platform=macOS,arch=arm64' build ;;
  ios)  xc -destination 'generic/platform=iOS Simulator' ARCHS=arm64 build ;;
  run)  xc -destination 'platform=macOS,arch=arm64' build -quiet && open "$VELORA_BUILD/dd/Build/Products/Debug/Velora.app" ;;
esac
