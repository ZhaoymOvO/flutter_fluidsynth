#!/usr/bin/env bash
# Build release Linux bundle and package it as a .tar.gz archive in dist/linux/.
# Usage: ./scripts/build_linux.sh

set -euo pipefail

if [[ "$(uname -s)" != "Linux" ]]; then
  echo "Error: Linux builds must be run on Linux." >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

VERSION="$(awk -F': ' '/^version:/ {print $2; exit}' pubspec.yaml | tr -d '[:space:]')"
ARCH="$(uname -m)"
OUT_DIR="${ROOT_DIR}/dist/linux"
mkdir -p "${OUT_DIR}"

echo "[Linux] Fetching Flutter dependencies..."
flutter pub get

echo "[Linux] Building release Linux bundle..."
flutter build linux --release

BUNDLE_DIR="$(find build/linux -type d -path '*/release/bundle' | head -n 1)"
if [[ -z "${BUNDLE_DIR}" || ! -d "${BUNDLE_DIR}" ]]; then
  echo "Error: Could not locate release bundle under build/linux" >&2
  exit 1
fi

ARCHIVE_PATH="${OUT_DIR}/SynthBox-${VERSION}-linux-${ARCH}.tar.gz"
rm -f "${ARCHIVE_PATH}"
echo "[Linux] Packaging bundle into ${ARCHIVE_PATH}..."
tar -czf "${ARCHIVE_PATH}" -C "${BUNDLE_DIR}" .

echo "[Linux] Build complete. Artifacts in ${OUT_DIR}:"
ls -lh "${OUT_DIR}"
