<div align="center">

<img src="ios/icons/AppIcon60x60@3x.png" width="96" alt="nX-U8EmuiOS Logo"/>

# nX-U8EmuiOS (CasioEmuMsvc iOS Port)

**An unofficial iOS 14.0+ (`arm64`) port of [telecomadm1145/CasioEmuMsvc](https://github.com/telecomadm1145/CasioEmuMsvc) - a high-performance emulator and debugger for Casio nX-U8/100 & nX-U16/100 calculators.**


[![License](https://img.shields.io/github/license/EnderMinecraft/ios-port-casioemumsvc)](LICENSE)
[![Platform](https://img.shields.io/badge/%E2%80%8B-iOS%2014%2B-7f7dff?logo=apple&logoColor=white)]()
[![Stars](https://img.shields.io/github/stars/EnderMinecraft/ios-port-casioemumsvc)](https://github.com/EnderMinecraft/ios-port-casioemumsvc/stargazers)
[![Discord](https://img.shields.io/discord/1579733345741570149?label=Discord&logo=discord&)](https://discord.gg/dUeJMbTyh)
[![Build iOS IPA](https://github.com/EnderMinecraft/ios-port-casioemumsvc/actions/workflows/build.yml/badge.svg)](https://github.com/EnderMinecraft/ios-port-casioemumsvc/actions/workflows/build.yml)
</div>

---

> [!NOTE]
> **AI-Assisted Port Disclaimer**
>
> This repository and iOS port were created with **AI assistance** on top of the upstream [CasioEmuMsvc](https://github.com/telecomadm1145/CasioEmuMsvc) project. Non-iOS build targets, desktop plugins, and unrelated platform toolchains have been stripped on the `pureios` branch to keep this fork minimal and focused on iOS.

---
 <a href="sidestore://source?url=https://enderminecraft.github.io/source.json">
 <img width="169" alt="sidestore_badge" src="docs/image/sidestore.png" />
 </a>

[https://enderminecraft.github.io/source.json](https://enderminecraft.github.io/source.json)


## iOS Port Features

### Native iOS Interface
- **Native Model Browser**: Replaces the startup table with a native iOS list featuring live search, **All / Real HW / Emu** filters, a **Recently Used** section, pull-to-refresh, and swipe-to-delete.
- **Long-Press Preview & Quick Actions**: Press and hold any model to preview its calculator face and metadata, with quick actions to **Launch**, **Edit**, **Export**, or **Delete**.
- **Native Tools Sheet & Top-Bar Pills**: Compact **Tools** and **Return to Menu** icon buttons at the top of the screen-using **Liquid Glass** on iOS 26+ (and system blur on iOS 14-18)-opening a native iOS sheet for speed, reset, screenshots, and debugger windows.
- **Native Online Mode**: Dedicated iOS sheet for browsing, signing in, and downloading models from an online server (with optional debug API key fields).
- **Classic UI Switch**: Toggle **Use Classic ImGui UI** in Settings anytime to switch between the native iOS UI and the original ImGui interface.


| Main Menu | Edit Model | Tools | Preview popup | Online mode |
| :---: | :---: | :---: | :---: | :---: |
|<img height="350" alt="Untitled design (2)" src="https://github.com/user-attachments/assets/fae6ce42-f768-4fa2-b468-b30a93ccf056" />|<img height="350" alt="Untitled design (1)" src="https://github.com/user-attachments/assets/d5c08bc0-c260-4c35-bb03-1a467bc3396d" /> |<img height="350" alt="Untitled design (3)" src="https://github.com/user-attachments/assets/38855cc6-2461-44ed-8a6d-0f29c456745a" /> | <img height="350" alt="Untitled design (4)" src="https://github.com/user-attachments/assets/33888497-b1f8-47f0-ad20-d404aeffbfc1" /> | <img height="350" alt="Untitled design (5)" src="https://github.com/user-attachments/assets/18befef5-2286-41bd-882c-936acb8489b0" /> |




### iOS Integration & Workflow
- **ROM Import & Unencrypted Export**: Import `.package` ROMs from **Files** or **Open In** with a native password prompt for encrypted packages, and export models with an option to **skip encryption** directly to the iOS Share Sheet.
- **Client-Side Rename & Clock Override**: Rename models and set per-model **Clock Speed Overrides (Hz)**.
- **iOS Share Sheet Screenshots**: Capture and share calculator screenshots directly to Photos, Files, or AirDrop.
- **Background Auto-Save**: Automatically flushes RAM/flash state when switching apps or minimizing.


### Input, Display & Compatibility
- **True Multi-Touch Keypad & Haptic Feedback**: Supports simultaneous key presses (e.g., `SHIFT` + key) with native iOS haptic feedback.
- **Landscape Split Layout**: Automatically places the calculator on the left and debugger windows on the right in landscape, with unrestricted window resizing and inertial touch scrolling.
- **Native Fonts & Adaptive Theme**: Uses the iOS system font with CoreText CJK fallback (Chinese, Japanese, Korean), Retina HiDPI scaling, safe-area support, and **Adaptive / Light / Dark** theme syncing.
- **JIT-less Sideloading**: Built for **iOS 14.0+ (`arm64`)** and packaged as a JIT-less `.ipa` ready for **TrollStore** and **LiveContainer**.

| iPhone | iPad |
| :---: | :---: |
|<img height="350" alt="IMG_5403" src="https://github.com/user-attachments/assets/6279e858-cd75-4602-a7a0-de5c6987e857" />|<img height="350" alt="IMG_0159" src="https://github.com/user-attachments/assets/32f695a6-0816-4221-997e-29fb37ef4c28" /> |
---

## Adding Calculator ROMs / Models on iOS

1. Launch **nX-U8EmuiOS** once so it initializes its `Documents` directory (`models/`, `locales/`, `screenshots/`, `recordings/`, `imports/`, `exports/`).
2. Open the iOS **Files** app → **On My iPhone** (or **On My iPad**) → **nX-U8EmuiOS** → **`models/`** and copy your model folders or `.package` files there (or import them from the main menu).
---
## Setting up your own online server
- Please refer to: [Setting up your own server](online_server/README.md)
---
## Tested configuration

- iPhone 12 - iOS 27.0.1 (Sideload + LiveContainer)
- iPad 7 - iOS 15.6 (TrollStore)
- iPhone 12 Pro Max - iOS 16.6.1 (TrollStore)
- iPhone 16e - iOS 27.0.1 (LiveContainer)
- iPhone 12 Pro Max - iOS 26.6.2 (LiveContainer)

---
## Building the `.ipa`

### GitHub Actions (Recommended)
Push to the repository or trigger the **Build iOS IPA** workflow (`.github/workflows/build.yml`). It configures CMake with **Ninja** (`arm64`, iOS 14.0+ SDK, `libcurl` Secure Transport), caches `build-ios`, and uploads `Release-iOS-TrollStore-LiveContainer` (`nX-U8EmuiOS-iOS-TrollStore-LiveContainer.ipa`).

### Local macOS Build
Requires Xcode (iOS SDK), CMake, and Ninja (`ldid` or `codesign` for ad-hoc signing):

```bash
git submodule update --init --recursive
chmod +x ios/build-ios.sh
./ios/build-ios.sh
```

The output `.ipa` is written to `build-ios/nX-U8EmuiOS-iOS-TrollStore-LiveContainer.ipa`.

---

## Credits & Upstream

- Upstream project: [telecomadm1145/CasioEmuMsvc](https://github.com/telecomadm1145/CasioEmuMsvc)
