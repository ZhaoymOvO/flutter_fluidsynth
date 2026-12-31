#!/usr/bin/env bash
# Build release iOS artifact (IPA or unsigned .app archive) on macOS.
# Usage: ./scripts/build_ios.sh [--no-codesign]

set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: iOS builds require macOS with Xcode." >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

NO_CODESIGN=false

for arg in "$@"; do
  case "${arg}" in
    --no-codesign)
      NO_CODESIGN=true
      ;;
    -h|--help)
      echo "Usage: $0 [--no-codesign]"
      exit 0
      ;;
    *)
      echo "Unknown option: ${arg}" >&2
      exit 1
      ;;
  esac
done

VERSION="$(awk -F': ' '/^version:/ {print $2; exit}' pubspec.yaml | tr -d '[:space:]')"
OUT_DIR="${ROOT_DIR}/dist/ios"
mkdir -p "${OUT_DIR}"

echo "[iOS] Fetching Flutter dependencies..."
flutter pub get

if [[ "${NO_CODESIGN}" == "true" ]]; then
  echo "[iOS] Building unsigned release app..."
  flutter build ios --release --no-codesign
  APP_PATH="${ROOT_DIR}/build/ios/iphoneos/Runner.app"
  if [[ ! -d "${APP_PATH}" ]]; then
    echo "Error: Expected Runner.app at ${APP_PATH}" >&2
    exit 1
  fi
  ARCHIVE_PATH="${OUT_DIR}/SynthBox-${VERSION}-ios-unsigned.zip"
  rm -f "${ARCHIVE_PATH}"
  ditto -c -k --sequesterRsrc --keepParent "${APP_PATH}" "${ARCHIVE_PATH}"
else
  echo "[iOS] Building signed release IPA..."
  flutter build ipa --release
  IPA_FILE="$(find build/ios/ipa -maxdepth 1 -name '*.ipa' | head -n 1)"
  if [[ -z "${IPA_FILE}" ]]; then
    echo "Error: No .ipa file found in build/ios/ipa" >&2
    exit 1
  fi
  cp "${IPA_FILE}" "${OUT_DIR}/SynthBox-${VERSION}-ios.ipa"
fi

echo "[iOS] Build complete. Artifacts in ${OUT_DIR}:"
ls -lh "${OUT_DIR}"
