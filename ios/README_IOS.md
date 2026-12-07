# nX-U8EmuiOS (CasioEmuMsvc iOS Port)

## Target Support
- **OS:** iOS / iPadOS 14.0+ (`arm64`, iPhone & iPad)
- **Installers:** TrollStore, LiveContainer, Sideload
- **JIT:** Not required

## Building the `.ipa`
### Option 1: GitHub Actions
Run the **Build iOS IPA** workflow (`workflow_dispatch`) and select target `ios` (or `all`) to produce `nX-U8EmuiOS.ipa`.

### Option 2: Locally on macOS (Xcode 14+ / 15+ / 16+)
```bash
git submodule update --init --recursive
chmod +x ios/build-ios.sh
./ios/build-ios.sh
```
Output: `build-ios/nX-U8EmuiOS.ipa`

## Installing & Adding ROMs
1. Install `nX-U8EmuiOS.ipa` in **TrollStore** or import it into **LiveContainer**.
2. Launch once so bundled `locales/` and `roms.db` are synced into the writable `Documents` folder.
3. Open the iOS **Files** app -> **On My iPhone** -> **nX-U8EmuiOS** (or the app's Data folder in LiveContainer) to add models/ROMs under `models/` or import `.package`/ROM files via the in-app file picker.
4. Screenshots and frame recordings are saved under `Documents/screenshots/` and `Documents/recordings/`.
