#!/usr/bin/env bash
# Build release Linux bundle and package it as a .tar.gz archive and/or AppImage in dist/linux/.
# Usage: ./scripts/build_linux.sh [--appimage] [--appimage-only]

set -euo pipefail

if [[ "$(uname -s)" != "Linux" ]]; then
  echo "Error: Linux builds must be run on Linux." >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

BUILD_TAR=true
BUILD_APPIMAGE=false

for arg in "$@"; do
  case "${arg}" in
    --appimage)
      BUILD_APPIMAGE=true
      ;;
    --appimage-only)
      BUILD_TAR=false
      BUILD_APPIMAGE=true
      ;;
    -h|--help)
      echo "Usage: $0 [--appimage] [--appimage-only]"
      exit 0
      ;;
    *)
      echo "Unknown option: ${arg}" >&2
      exit 1
      ;;
  esac
done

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

if [[ "${BUILD_TAR}" == "true" ]]; then
  ARCHIVE_PATH="${OUT_DIR}/SynthBox-${VERSION}-linux-${ARCH}.tar.gz"
  rm -f "${ARCHIVE_PATH}"
  echo "[Linux] Packaging bundle into ${ARCHIVE_PATH}..."
  tar -czf "${ARCHIVE_PATH}" -C "${BUNDLE_DIR}" .
fi

if [[ "${BUILD_APPIMAGE}" == "true" ]]; then
  APPIMAGETOOL_BIN="${APPIMAGETOOL:-}"
  if [[ -z "${APPIMAGETOOL_BIN}" ]]; then
    if command -v appimagetool >/dev/null 2>&1; then
      APPIMAGETOOL_BIN="$(command -v appimagetool)"
    else
      CACHED_TOOL="${ROOT_DIR}/.dart_tool/appimagetool-${ARCH}.AppImage"
      if [[ ! -x "${CACHED_TOOL}" ]]; then
        TOOL_URL="https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-${ARCH}.AppImage"
        echo "[Linux] Downloading appimagetool from ${TOOL_URL}..."
        mkdir -p "$(dirname "${CACHED_TOOL}")"
        if ! curl -fsSL "${TOOL_URL}" -o "${CACHED_TOOL}"; then
          echo "Error: Failed to download appimagetool. Install appimagetool or set APPIMAGETOOL env var." >&2
          exit 1
        fi
        chmod +x "${CACHED_TOOL}"
      fi
      APPIMAGETOOL_BIN="${CACHED_TOOL}"
    fi
  fi

  APPDIR="$(mktemp -d)"
  trap 'rm -rf "${APPDIR}"' EXIT

  mkdir -p "${APPDIR}/usr/bin"
  cp -a "${BUNDLE_DIR}/." "${APPDIR}/usr/bin/"

  cat > "${APPDIR}/AppRun" << 'EOF'
#!/usr/bin/env bash
HERE="$(dirname "$(readlink -f "${0}")")"
exec "${HERE}/usr/bin/SynthBox" "$@"
EOF
  chmod +x "${APPDIR}/AppRun"

  cat > "${APPDIR}/SynthBox.desktop" << 'EOF'
[Desktop Entry]
Type=Application
Name=SynthBox
Comment=Flutter FluidSynth Music Box
Exec=SynthBox
Icon=synthbox
Categories=AudioVideo;Audio;Music;
Terminal=false
EOF

  ICON_SRC="${ROOT_DIR}/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_256.png"
  if [[ -f "${ICON_SRC}" ]]; then
    cp "${ICON_SRC}" "${APPDIR}/synthbox.png"
    cp "${ICON_SRC}" "${APPDIR}/.DirIcon"
  fi

  chmod -R a+rX "${APPDIR}"
  chmod a+rx "${APPDIR}/AppRun"

  APPIMAGE_PATH="${OUT_DIR}/SynthBox-${VERSION}-linux-${ARCH}.AppImage"
  rm -f "${APPIMAGE_PATH}"
  echo "[Linux] Building AppImage at ${APPIMAGE_PATH}..."
  ARCH="${ARCH}" "${APPIMAGETOOL_BIN}" --appimage-extract-and-run "${APPDIR}" "${APPIMAGE_PATH}"
fi

echo "[Linux] Build complete. Artifacts in ${OUT_DIR}:"
ls -lh "${OUT_DIR}"
