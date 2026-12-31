# Build Scripts

Release build scripts for packaging SynthBox across all supported platforms.
All scripts read the app version from `pubspec.yaml`, run `flutter pub get`, build in release mode, and place packaged artifacts under `dist/<platform>/`.

## Scripts Overview

| Platform | Script | Host OS Required | Output Directory |
| :--- | :--- | :--- | :--- |
| Android (Bash) | `scripts/build_android.sh` | macOS / Linux | `dist/android/` |
| Android (PowerShell) | `scripts/build_android.ps1` | Windows | `dist/android/` |
| iOS | `scripts/build_ios.sh` | macOS (Xcode) | `dist/ios/` |
| macOS | `scripts/build_macos.sh` | macOS (Xcode) | `dist/macos/` |
| Windows | `scripts/build_windows.ps1` | Windows (VS C++ toolchain) | `dist/windows/` |
| Linux | `scripts/build_linux.sh` | Linux | `dist/linux/` |

---

## Usage

Run all commands from the project root directory.

### 1. Android

**macOS / Linux (`build_android.sh`)**

```bash
# Build universal APK + AAB (default)
./scripts/build_android.sh

# Build split-per-ABI APKs + AAB
./scripts/build_android.sh --split-abi

# Build APK only or AAB only
./scripts/build_android.sh --apk-only
./scripts/build_android.sh --aab-only
```

**Windows PowerShell (`build_android.ps1`)**

```powershell
# Build universal APK + AAB (default)
.\scripts\build_android.ps1

# Build split-per-ABI APKs + AAB
.\scripts\build_android.ps1 -SplitAbi

# Build APK only or AAB only
.\scripts\build_android.ps1 -ApkOnly
.\scripts\build_android.ps1 -AabOnly
```

### 2. iOS (macOS only)

```bash
# Build signed release IPA
./scripts/build_ios.sh

# Build unsigned Runner.app archive (ZIP) without provisioning profile
./scripts/build_ios.sh --no-codesign
```

### 3. macOS (macOS only)

```bash
# Build .app and package into both .zip and .dmg (default)
./scripts/build_macos.sh

# Build .app and package into .zip only
./scripts/build_macos.sh --zip-only
```

### 4. Windows (Windows PowerShell only)

```powershell
# Build release Windows app and package into .zip
.\scripts\build_windows.ps1
```

> Note: If PowerShell blocks script execution, run with `powershell -ExecutionPolicy Bypass -File .\scripts\build_windows.ps1` (or `build_android.ps1`).

### 5. Linux (Linux only)

```bash
# Build release Linux bundle and package into .tar.gz (default)
./scripts/build_linux.sh

# Build both .tar.gz and .AppImage
./scripts/build_linux.sh --appimage

# Build .AppImage only
./scripts/build_linux.sh --appimage-only
```

> Note: AppImage generation uses `appimagetool` from `PATH` (or `APPIMAGETOOL` env var) and automatically downloads it into `.dart_tool/` if not found.
