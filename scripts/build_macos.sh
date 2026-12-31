#!/usr/bin/env bash
# Build release macOS .app and package it into a DMG (and ZIP) in dist/macos/.
# Usage: ./scripts/build_macos.sh [--zip-only]

set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: macOS builds require macOS with Xcode." >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

ZIP_ONLY=false
for arg in "$@"; do
  case "${arg}" in
    --zip-only)
      ZIP_ONLY=true
      ;;
    -h|--help)
      echo "Usage: $0 [--zip-only]"
      exit 0
      ;;
    *)
      echo "Unknown option: ${arg}" >&2
      exit 1
      ;;
  esac
done

VERSION="$(awk -F': ' '/^version:/ {print $2; exit}' pubspec.yaml | tr -d '[:space:]')"
OUT_DIR="${ROOT_DIR}/dist/macos"
mkdir -p "${OUT_DIR}"

echo "[macOS] Fetching Flutter dependencies..."
flutter pub get

echo "[macOS] Building release macOS app..."
flutter build macos --release

APP_PATH="$(find build/macos/Build/Products/Release -maxdepth 1 -name '*.app' | head -n 1)"
if [[ -z "${APP_PATH}" || ! -d "${APP_PATH}" ]]; then
  echo "Error: Could not locate built .app in build/macos/Build/Products/Release" >&2
  exit 1
fi

APP_NAME="$(basename "${APP_PATH}")"
ZIP_PATH="${OUT_DIR}/SynthBox-${VERSION}-macos.zip"
rm -f "${ZIP_PATH}"
echo "[macOS] Packaging ${APP_NAME} into ${ZIP_PATH}..."
ditto -c -k --sequesterRsrc --keepParent "${APP_PATH}" "${ZIP_PATH}"

if [[ "${ZIP_ONLY}" == "false" ]] && command -v hdiutil >/dev/null 2>&1; then
  DMG_PATH="${OUT_DIR}/SynthBox-${VERSION}-macos.dmg"
  STAGING_DIR="$(mktemp -d)"
  trap 'rm -rf "${STAGING_DIR}"' EXIT
  cp -R "${APP_PATH}" "${STAGING_DIR}/"
  ln -s /Applications "${STAGING_DIR}/Applications"
  rm -f "${DMG_PATH}"
  echo "[macOS] Creating DMG image at ${DMG_PATH}..."
  hdiutil create -volname "SynthBox" -srcfolder "${STAGING_DIR}" -ov -format UDZO "${DMG_PATH}" >/dev/null
fi

echo "[macOS] Build complete. Artifacts in ${OUT_DIR}:"
ls -lh "${OUT_DIR}"
