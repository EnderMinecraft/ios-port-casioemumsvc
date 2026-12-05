# CasioEmuMsvc iOS 16+ Port (TrollStore & LiveContainer)

## Target Support
- **OS:** iOS / iPadOS 16.0+ (`arm64`, iPhone & iPad)
- **Installers:** TrollStore (iOS 16.0–16.6.1, 16.7 RC, 17.0) and LiveContainer (iOS 16+)
- **JIT:** Not required (uses the ARM64 C++ interpreter; `JitU8` is x86-only)

## Building the `.ipa`
### Option 1: GitHub Actions
Run the **Auto build and pre-release** workflow (`workflow_dispatch`) and select target `ios` (or `all`) to produce `CasioEmuMsvc-iOS16-TrollStore-LiveContainer.ipa`.

### Option 2: Locally on macOS (Xcode 14+ / 15+ / 16+)
```bash
git submodule update --init --recursive
chmod +x ios/build-ios.sh
./ios/build-ios.sh
```
Output: `build-ios/CasioEmuMsvc-iOS16-TrollStore-LiveContainer.ipa`

## Installing & Adding ROMs
1. Install `CasioEmuMsvc-iOS16-TrollStore-LiveContainer.ipa` in **TrollStore** or import it into **LiveContainer**.
2. Launch once so bundled `locales/` and `roms.db` are synced into the writable `Documents` folder.
3. Open the iOS **Files** app -> **On My iPhone** -> **CasioEmuMsvc** (or the app's Data folder in LiveContainer) to add models/ROMs under `models/` or import `.package`/ROM files via the in-app file picker.
4. Screenshots and frame recordings are saved under `Documents/screenshots/` and `Documents/recordings/`.
