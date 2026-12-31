#!/usr/bin/env bash
# Build release Android artifacts (APK and AAB) and copy them to dist/android/.
# Usage: ./scripts/build_android.sh [--split-abi] [--aab-only] [--apk-only]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

SPLIT_ABI=false
BUILD_APK=true
BUILD_AAB=true

for arg in "$@"; do
  case "${arg}" in
    --split-abi)
      SPLIT_ABI=true
      ;;
    --aab-only)
      BUILD_APK=false
      BUILD_AAB=true
      ;;
    --apk-only)
      BUILD_APK=true
      BUILD_AAB=false
      ;;
    -h|--help)
      echo "Usage: $0 [--split-abi] [--aab-only] [--apk-only]"
      exit 0
      ;;
    *)
      echo "Unknown option: ${arg}" >&2
      exit 1
      ;;
  esac
done

VERSION="$(awk -F': ' '/^version:/ {print $2; exit}' pubspec.yaml | tr -d '[:space:]')"
OUT_DIR="${ROOT_DIR}/dist/android"
mkdir -p "${OUT_DIR}"

echo "[Android] Fetching Flutter dependencies..."
flutter pub get

if [[ "${BUILD_APK}" == "true" ]]; then
  if [[ "${SPLIT_ABI}" == "true" ]]; then
    echo "[Android] Building split-per-abi release APKs..."
    flutter build apk --release --split-per-abi
    for apk in build/app/outputs/flutter-apk/app-*-release.apk; do
      abi="$(basename "${apk}" | sed -E 's/app-(.*)-release\.apk/\1/')"
      cp "${apk}" "${OUT_DIR}/SynthBox-${VERSION}-android-${abi}.apk"
    done
  else
    echo "[Android] Building universal release APK..."
    flutter build apk --release
    cp build/app/outputs/flutter-apk/app-release.apk \
      "${OUT_DIR}/SynthBox-${VERSION}-android-universal.apk"
  fi
fi

if [[ "${BUILD_AAB}" == "true" ]]; then
  echo "[Android] Building release App Bundle (AAB)..."
  flutter build appbundle --release
  cp build/app/outputs/bundle/release/app-release.aab \
    "${OUT_DIR}/SynthBox-${VERSION}-android.aab"
fi

echo "[Android] Build complete. Artifacts in ${OUT_DIR}:"
ls -lh "${OUT_DIR}"
