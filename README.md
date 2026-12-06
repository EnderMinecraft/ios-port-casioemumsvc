<div align="center">

<img src="ios/icons/AppIcon60x60@3x.png" width="96" alt="CasioEmuMsvc Logo"/>

# CasioEmuMsvc (iOS 14+ Port)

**An unofficial iOS 14.0+ (`arm64`) port of [telecomadm1145/CasioEmuMsvc](https://github.com/telecomadm1145/CasioEmuMsvc) — a high-performance emulator and debugger for Casio nX-U8/100 & nX-U16/100 calculators, packaged for TrollStore and LiveContainer.**


[![License](https://img.shields.io/github/license/EnderMinecraft/ios-port-casioemumsvc)](LICENSE)
[![Platform](https://img.shields.io/badge/%E2%80%8B-iOS%2016%2B-7f7dff?logo=apple&logoColor=white)]()
[![Stars](https://img.shields.io/github/stars/EnderMinecraft/ios-port-casioemumsvc)](https://github.com/EnderMinecraft/ios-port-casioemumsvc/stargazers)
[![Discord](https://img.shields.io/discord/NM39VPdJTf?label=Discord&logo=discord&)](https://discord.gg/NM39VPdJTf)
[![Build iOS IPA](https://github.com/EnderMinecraft/ios-port-casioemumsvc/actions/workflows/build.yml/badge.svg)](https://github.com/EnderMinecraft/ios-port-casioemumsvc/actions/workflows/build.yml)
</div>

---

> [!NOTE]
> **AI-Assisted Port Disclaimer**
>
> This repository and iOS port were created with **AI assistance** on top of the upstream [CasioEmuMsvc](https://github.com/telecomadm1145/CasioEmuMsvc) project. Non-iOS build targets, desktop plugins, and unrelated platform toolchains have been stripped on the `pureios` branch to keep this fork minimal and focused on iOS.

---

## iOS Port Features

- **iOS 14.0+ (`arm64`) IPA** — JIT-less C++ interpreter execution, compatible with **TrollStore** and **LiveContainer** without JIT entitlements.
- **Native Retina HiDPI & Safe Area Support** — Crisp SVG/PNG calculator skins, LCD rendering, and ImGui debugger UI aligned with iOS notch, Dynamic Island, and home indicator insets.
- **Mobile Touch Controls** — Tap, long-press (sticky keys / context menus), one-finger drag-to-scroll for model lists and debugger windows, and haptic feedback via `UIImpactFeedbackGenerator`.
- **Files App & Document Picker Integration** — Exposes the app's `Documents` folder in the iOS **Files** app (`On My iPhone/iPad > CasioEmuMsvc`) and supports native import/export via `UIDocumentPickerViewController`.
- **Full Debugger & Tools** — Disassembler, hex/memory viewer, watch window, breakpoints, snapshots, and online model browser.

---

## Adding Calculator ROMs / Models on iOS

1. Launch **CasioEmuMsvc** once so it initializes its `Documents` directory (`models/`, `locales/`, `screenshots/`, `recordings/`, `imports/`, `exports/`).
2. Open the iOS **Files** app → **On My iPhone** (or **On My iPad**) → **CasioEmuMsvc** → **`models/`** and copy your model folders or `.package` files there (or import them from the main menu).

---

## Building the `.ipa`

### GitHub Actions (Recommended)
Push to the repository or trigger the **Build iOS IPA** workflow (`.github/workflows/build.yml`). It configures CMake with **Ninja** (`arm64`, iOS 14.0+ SDK, `libcurl` Secure Transport), caches `build-ios`, and uploads `Release-iOS16-TrollStore-LiveContainer` (`CasioEmuMsvc-iOS16-TrollStore-LiveContainer.ipa`).

### Local macOS Build
Requires Xcode (iOS SDK), CMake, and Ninja (`ldid` or `codesign` for ad-hoc signing):

```bash
git submodule update --init --recursive
chmod +x ios/build-ios.sh
./ios/build-ios.sh
```

The output `.ipa` is written to `build-ios/CasioEmuMsvc-iOS16-TrollStore-LiveContainer.ipa`.

---

## Credits & Upstream

- Upstream project: [telecomadm1145/CasioEmuMsvc](https://github.com/telecomadm1145/CasioEmuMsvc)
- Upstream documentation: [English](https://www.google.com/search?q=docs%2FREADME.en.md) · [中文](https://www.google.com/search?q=docs%2FREADME.zh-CN.md) · [Tiếng Việt](https://www.google.com/search?q=docs%2FREADME.vi.md)
